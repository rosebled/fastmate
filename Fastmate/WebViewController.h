#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@class WKWebView, WKScriptMessage;

@interface WebViewController : NSViewController

@property (nonatomic, readonly, nullable) WKWebView *webView;

- (void)setBaseURL:(NSURL *)baseURL;
- (void)composeNewEmail;
- (void)focusSearchField;
- (BOOL)nextMessage;
- (BOOL)previousMessage;
- (void)handleNotificationClickWithIdentifier:(NSString *)identifier;
- (void)reload;

@property (nonatomic, strong) NSDictionary<NSString *, NSNumber *> *mailboxes; // Name -> unreadCount
@property (nonatomic, strong) NSArray<NSString *> *mailboxesExcludedFromTotal; // Spam and Trash: not in the all-folders count
@property (nonatomic, strong, nullable) NSURL *currentlyViewedAttachment;

/// Receives the page's "Notification" (post) and "NotificationClose" (remove) messages
@property (nonatomic, copy, nullable) void (^notificationHandler)(WKScriptMessage *);

@end

NS_ASSUME_NONNULL_END
