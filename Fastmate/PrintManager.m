#import "PrintManager.h"
@import WebKit;
@import PDFKit;

@interface PrintManager()

@property (nonatomic, strong) NSPrintInfo *printInfo;
@property (nonatomic, strong, nullable) NSURLSessionDataTask *pdfFetchTask;

@end

@implementation PrintManager

+ (instancetype)sharedInstance {
    static PrintManager *sharedInstance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedInstance = [PrintManager new];
    });
    return sharedInstance;
}

- (instancetype)init {
    if (self = [super init]) {
        _printInfo = [NSPrintInfo sharedPrintInfo];
        _printInfo.topMargin = 0;
        _printInfo.bottomMargin = 0;
        _printInfo.rightMargin = 20;
        _printInfo.leftMargin = 20;
    }
    return self;
}

- (void)printControllerContent:(WebViewController *)controller {
    WKWebView *webView = controller.webView;
    if (webView == nil) {
        return;
    }

    NSURL *attachment = controller.currentlyViewedAttachment;
    if (attachment && [attachment.absoluteString rangeOfString:@".pdf" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        // If user is viewing a PDF attachment, print the PDF itself. Fetch it off the main thread,
        // and fall back to printing the page if it can't be loaded or printed.
        if (self.pdfFetchTask != nil || ![self canShowPrintSheetForWebView:webView]) {
            return;
        }
        __weak WebViewController *weakController = controller;
        self.pdfFetchTask = [NSURLSession.sharedSession dataTaskWithURL:attachment completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self.pdfFetchTask = nil;
                // Drop the result if the user has moved on from this attachment meanwhile
                if (![weakController.currentlyViewedAttachment isEqual:attachment]) {
                    return;
                }
                PDFDocument *document = data ? [[PDFDocument alloc] initWithData:data] : nil;
                NSPrintOperation *operation = [document printOperationForPrintInfo:self.printInfo scalingMode:kPDFPrintPageScaleToFit autoRotate:YES];
                if (operation) {
                    [self runPrintOperation:operation forWebView:webView];
                } else {
                    [self printWebView:webView frame:nil];
                }
            });
        }];
        [self.pdfFetchTask resume];
        return;
    }

    [self printWebView:webView frame:nil];
}

- (void)printWebView:(WKWebView *)webView frame:(nullable id)frame {
    NSPrintOperation *operation = nil;
    SEL frameSelector = NSSelectorFromString(@"_printOperationWithPrintInfo:forFrame:");
    if (frame && [webView respondsToSelector:frameSelector]) {
        // Private, but it's what Safari uses to print a single frame (e.g. a print iframe)
        NSPrintOperation *(*printForFrame)(id, SEL, NSPrintInfo *, id) = (void *)[webView methodForSelector:frameSelector];
        operation = printForFrame(webView, frameSelector, self.printInfo, frame);
    }
    if (operation == nil) {
        operation = [webView printOperationWithPrintInfo:self.printInfo];
    }
    if (operation == nil) {
        return;
    }
    // WKWebView prints blank pages unless the printing view has a size
    operation.view.frame = webView.bounds;
    [self runPrintOperation:operation forWebView:webView];
}

- (void)runPrintOperation:(NSPrintOperation *)operation forWebView:(WKWebView *)webView
{
    operation.jobTitle = [self emailTitleFromPageTitle:webView.title] ?: webView.title;
    operation.showsPrintPanel = YES;
    operation.showsProgressPanel = YES;
    if (![self canShowPrintSheetForWebView:webView]) {
        return;
    }
    NSWindow *window = [self windowForWebView:webView];
    // Must run modally for a window: WKWebView renders print pages asynchronously
    [operation runOperationModalForWindow:window delegate:nil didRunSelector:nil contextInfo:nil];
}

- (nullable NSWindow *)windowForWebView:(WKWebView *)webView
{
    return webView.window ?: NSApp.mainWindow;
}

/// False when there's no window to attach the print sheet to, or a sheet or print job is already showing
- (BOOL)canShowPrintSheetForWebView:(WKWebView *)webView
{
    NSWindow *window = [self windowForWebView:webView];
    return window != nil && window.attachedSheet == nil && NSPrintOperation.currentOperation == nil;
}

- (nullable NSString *)emailTitleFromPageTitle:(nullable NSString *)title
{
    if (title == nil) {
        return nil;
    }
    // Page titles look like "Inbox – Subject | Fastmail"; use the subject as the default PDF name
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:@"– (.*) \\| Fastmail" options:0 error:nil];
    NSTextCheckingResult *result = [regex firstMatchInString:title options:0 range:NSMakeRange(0, title.length)];
    if (result && result.numberOfRanges > 1) {
        return [title substringWithRange:[result rangeAtIndex:1]];
    }
    return nil;
}

#pragma mark - Header and footer

- (CGFloat)headerHeight
{
    return 50.0;
}

- (CGFloat)footerHeight
{
    return 50.0;
}

- (NSDictionary *)headerFooterAttributes
{
    return @{NSFontAttributeName: [NSFont systemFontOfSize:7.0]};
}

- (void)drawHeaderInRect:(NSRect)rect title:(nullable NSString *)title
{
    CGFloat verticalOffset = 20.0;
    NSDictionary *fontAttributes = self.headerFooterAttributes;

    [title drawWithRect:CGRectOffset(rect, 0, verticalOffset) options:0 attributes:fontAttributes];

    NSDateFormatter *dateFormatter = [NSDateFormatter new];
    dateFormatter.dateStyle = NSDateFormatterShortStyle;
    dateFormatter.timeStyle = NSDateFormatterMediumStyle;
    NSString *dateString = [dateFormatter stringFromDate:NSDate.date];

    CGSize dateSize = [dateString sizeWithAttributes:fontAttributes];
    CGRect dateRect = CGRectMake(CGRectGetMaxX(rect) - dateSize.width, rect.origin.y + verticalOffset, dateSize.width, dateSize.height);

    [dateString drawWithRect:dateRect options:0 attributes:fontAttributes];
}

- (void)drawFooterInRect:(NSRect)rect URL:(nullable NSURL *)URL
{
    CGFloat verticalOffset = 20.0;
    NSDictionary *fontAttributes = self.headerFooterAttributes;
    [URL.absoluteString drawWithRect:CGRectOffset(rect, 0, verticalOffset) options:0 attributes:fontAttributes];

    NSPrintOperation *operation = NSPrintOperation.currentOperation;
    if (operation == nil) {
        return;
    }
    // Number pages within the range being printed, e.g. "Page 1 of 3" when printing pages 2-4
    NSRange pageRange = operation.pageRange;
    NSInteger pageNumber = operation.currentPage - (NSInteger)pageRange.location + 1;
    NSString *currentPageString = [NSString stringWithFormat:@"Page %@ of %@", @(pageNumber), @(pageRange.length)];
    CGSize pageSize = [currentPageString sizeWithAttributes:fontAttributes];
    CGRect pageRect = CGRectMake(CGRectGetMaxX(rect) - pageSize.width, rect.origin.y + verticalOffset, pageSize.width, pageSize.height);

    [currentPageString drawWithRect:pageRect options:0 attributes:fontAttributes];
}

@end
