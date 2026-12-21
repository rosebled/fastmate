#import <Foundation/Foundation.h>
#import "WebViewController.h"

@class WKWebView;

NS_ASSUME_NONNULL_BEGIN

/**
 Prints from the app's WKWebView the way Safari does: WebKit calls the web view's
 UI delegate when the page calls window.print() (in any frame), and for the header
 and footer of each printed page.
 */
@interface PrintManager : NSObject

+ (instancetype)sharedInstance;

/// Prints what the user is looking at (File -> Print): a PDF attachment if one is open, else the page.
- (void)printControllerContent:(WebViewController *)controller;

/// Prints a frame of the web view, or the main frame when `frame` is nil. `frame` is the
/// frame handle WebKit passes to the UI delegate's `_webView:printFrame:`.
- (void)printWebView:(WKWebView *)webView frame:(nullable id)frame;

- (CGFloat)headerHeight;
- (CGFloat)footerHeight;
- (void)drawHeaderInRect:(NSRect)rect title:(nullable NSString *)title;
- (void)drawFooterInRect:(NSRect)rect URL:(nullable NSURL *)URL;

@end

NS_ASSUME_NONNULL_END
