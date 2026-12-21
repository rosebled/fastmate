var Fastmate = {

    simulateKeyPress: function(key) {
        document.dispatchEvent(new KeyboardEvent('keydown', {'key': key}));
    },

    compose: function() {
        Fastmate.simulateKeyPress('c')
        return true
    },

    focusSearch: function() {
        Fastmate.simulateKeyPress('/')
        return true
    },

    nextMessage: function() {
        Fastmate.simulateKeyPress('k')
        return true
    },
        
    previousMessage: function() {
        Fastmate.simulateKeyPress('j')
        return true
    },
    
    getToolbarColor: function() {
        var toolbar = document.getElementsByClassName("v-PageHeader")[0];
        var style = window.getComputedStyle(toolbar);
        var color = style.getPropertyValue('background-color');
        return color;
    },

    getMailboxUnreadCounts: function() {
        var mailboxes = document.getElementsByClassName("v-MailboxSource");
        var result = {};
        for (var i = 0; i < mailboxes.length; ++i) {
            var mailbox = mailboxes[i];
            // Drafts and Scheduled aren't new mail; Spam and Trash are mail you don't need to read
            var excluded = ["drafts", "scheduled", "junk", "trash"];
            if (excluded.some(function(role) { return mailbox.classList.contains("v-MailboxSource--" + role); })) {
                continue;
            }
            var labelElement = mailbox.getElementsByClassName("app-source-name")[0];
            if (!labelElement) {
                continue;
            }
            var badgeElement = mailbox.getElementsByClassName("v-MailboxSource-badge")[0];
            var name = labelElement.textContent.trim();
            var count = 0;
            if (badgeElement) {
                var c = parseInt(badgeElement.textContent.replace(/[^0-9]/g, ""), 10);
                count = isNaN(c) ? 0 : c;
            }
            result[name] = count;
        }
        return result;
    },

    notifications: {}, // notification ID -> the page's Notification object, until clicked or closed

    // Called by the app when the user clicks a notification: runs the page's click handlers
    // (onclick and addEventListener('click')), which open the e-mail
    handleNotificationClick: function(id) {
        var notification = Fastmate.notifications[id];
        delete Fastmate.notifications[id];
        if (notification) {
            notification.dispatchEvent(new Event("click"));
        }
    },
    
    adjustV67Width: function() {
        document.getElementById("v67").style.maxWidth = "100%";
    },

    // Fastmail's DOM changes constantly; tell the app at most every 300 ms
    documentDidChangeTimer: null,

    documentDidChange: function() {
        if (Fastmate.documentDidChangeTimer !== null) {
            return;
        }
        Fastmate.documentDidChangeTimer = setTimeout(function() {
            Fastmate.documentDidChangeTimer = null;
            window.webkit.messageHandlers.DocumentDidChange.postMessage(null);
            Fastmate.addLinkMouseListeners();
        }, 300);
    },

    // Adds mouse enter/exit listeners to all <a> elements inside the e-mail message body
    addLinkMouseListeners: function() {
        var messageBody = document.getElementsByClassName("v-Message-body")[0];
        if (messageBody == null) {
            return;
        }

        var linkNodes = messageBody.getElementsByTagName("a");
        Array.prototype.forEach.call(linkNodes, function(link) {
            var href = link.href;
            link.addEventListener('mouseenter', e => {
                window.webkit.messageHandlers.LinkHover.postMessage(href);
            });
            link.addEventListener('mouseleave', e => {
                window.webkit.messageHandlers.LinkHover.postMessage(null);
            });
        });
    },
};

/**
 Web Notifications

 WKWebView doesn't show Web Notifications, so we replace the Notification constructor:
 each notification is sent to the app, which posts it to Notification Center. The page
 still gets a real Notification object, so its onclick/addEventListener handlers run
 when the user clicks the notification in Notification Center, and close() removes it.

 Permission always reads as granted: whether notifications show is up to macOS's
 notification settings for Fastmate.
*/
(function() {
    var NativeNotification = window.Notification;
    // IDs must stay unique across page reloads, because delivered notifications outlive the page
    var idPrefix = Date.now().toString(36) + "-";
    var nextID = 0;

    function FastmateNotification(title, options) {
        var id = idPrefix + (++nextID);
        var notification;
        try {
            notification = new NativeNotification(title, options);
        } catch (e) {
            notification = new EventTarget();
        }

        var nativeClose = notification.close;
        notification.close = function() {
            delete Fastmate.notifications[id];
            window.webkit.messageHandlers.NotificationClose.postMessage(id);
            if (nativeClose) {
                nativeClose.call(notification);
            }
        };

        Fastmate.notifications[id] = notification;
        // Fastmail rarely closes its notifications; keep only the most recent ones clickable
        var ids = Object.keys(Fastmate.notifications);
        for (var i = 0; i < ids.length - 50; ++i) {
            delete Fastmate.notifications[ids[i]];
        }
        window.webkit.messageHandlers.Notification.postMessage(JSON.stringify({
            "title": String(title),
            "options": { "body": options && options.body ? String(options.body) : null },
            "notificationID": id
        }));
        return notification;
    }

    if (NativeNotification) {
        FastmateNotification.prototype = NativeNotification.prototype;
    }
    Object.defineProperty(FastmateNotification, "permission", { get: function() { return "granted"; } });
    Object.defineProperty(FastmateNotification, "maxActions", { get: function() { return 0; } });
    FastmateNotification.requestPermission = function(callback) {
        if (typeof callback === "function") {
            callback("granted");
        }
        return Promise.resolve("granted");
    };

    window.Notification = FastmateNotification;
})();


/**
 Observe changes to the DOM
 */
var DOMObserver = new MutationObserver(function(mutations) { Fastmate.documentDidChange(); });
var config = {
    attributes: false,
    characterData: true,
    childList: true,
    subtree: true,
};
DOMObserver.observe(document.body, config);
