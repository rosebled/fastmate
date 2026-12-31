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

    // Returns { counts: folder name -> unread count, all: all-folders count, inbox: Inbox unread count },
    // or null when no folders can be found. Counts are what Fastmail's sidebar shows for each folder.
    getMailboxUnreadCounts: function() {
        return Fastmate.getMailboxUnreadCountsFromStore() || Fastmate.getMailboxUnreadCountsFromSidebar();
    },

    // Drafts and Scheduled hold mail you haven't sent yet, so they never count.
    // Spam and Trash are left out of the all-folders count, but can still be chosen as specific folders.
    newUnreadCounts: function() {
        // No prototype, so folders named "constructor" or "__proto__" are ordinary keys
        var result = { counts: Object.create(null), all: 0, inbox: 0 };
        result.add = function(name, role, count, isPrimaryInbox) {
            if (role === "drafts" || role === "scheduled") {
                return;
            }
            result.counts[name] = (result.counts[name] || 0) + count;
            if (role !== "junk" && role !== "trash") {
                result.all += count;
            }
            if (isPrimaryInbox) {
                result.inbox = count;
            }
        };
        return result;
    },

    // Fastmail's own mailbox store, which push keeps up to date on every screen (Calendar, Settings...),
    // not only while the mail sidebar is on screen. These are Fastmail internals: if they change, fall back.
    getMailboxUnreadCountsFromStore: function() {
        try {
            var store = window.FM && FM.store;
            var Mailbox = window.FM && FM.classes && FM.classes.Mailbox;
            if (!store || !Mailbox) {
                return null;
            }
            var mailboxes = store.getAll(Mailbox);
            var length = mailboxes.get("length");
            if (!length) {
                return null;
            }
            var primaryAccountId = store.getPrimaryAccountIdForType(Mailbox);
            var result = Fastmate.newUnreadCounts();
            var foundInbox = false;
            for (var i = 0; i < length; ++i) {
                var mailbox = mailboxes.at(i);
                var count = mailbox.get("badgeCount");
                if (!Number.isFinite(count)) {
                    return null; // Not the store we know
                }
                var role = mailbox.get("role");
                var isPrimaryInbox = role === "inbox" && mailbox.get("accountId") === primaryAccountId;
                foundInbox = foundInbox || isPrimaryInbox;
                result.add(mailbox.get("displayName") || mailbox.get("name"), role, count, isPrimaryInbox);
            }
            return foundInbox ? result : null;
        } catch (e) {
            return null;
        }
    },

    // The folder list in the sidebar, which only exists on mail screens
    getMailboxUnreadCountsFromSidebar: function() {
        var mailboxes = document.getElementsByClassName("v-MailboxSource");
        var roles = ["inbox", "drafts", "scheduled", "junk", "trash"];
        var result = Fastmate.newUnreadCounts();
        var foundInbox = false;
        for (var i = 0; i < mailboxes.length; ++i) {
            var mailbox = mailboxes[i];
            var labelElement = mailbox.getElementsByClassName("app-source-name")[0];
            if (!labelElement) {
                continue;
            }
            var role = roles.find(function(role) { return mailbox.classList.contains("v-MailboxSource--" + role); }) || null;
            var badgeElement = mailbox.getElementsByClassName("v-MailboxSource-badge")[0];
            var count = 0;
            if (badgeElement) {
                var c = parseInt(badgeElement.textContent.replace(/[^0-9]/g, ""), 10);
                count = isNaN(c) ? 0 : c;
            }
            var isPrimaryInbox = role === "inbox" && !foundInbox;
            foundInbox = foundInbox || isPrimaryInbox;
            result.add(labelElement.textContent.trim(), role, count, isPrimaryInbox);
        }
        return foundInbox ? result : null;
    },

    // Sends the unread counts to the app when they change. Called on DOM changes and on a timer, because
    // the store can change on screens whose DOM doesn't. On the login page (signed out) the counts are zero.
    // Otherwise it sends nothing when no folders can be found, so the app keeps the last counts.
    lastUnreadCounts: null,

    sendUnreadCountsIfChanged: function() {
        // Signed out: zero, even if Fastmail still holds the old folder list
        var result = /^\/log(in|out)\b/.test(location.pathname) ? Fastmate.newUnreadCounts() : Fastmate.getMailboxUnreadCounts();
        if (!result) {
            return;
        }
        var message = { counts: result.counts, all: result.all, inbox: result.inbox };
        var json = JSON.stringify(message);
        if (json === Fastmate.lastUnreadCounts) {
            return;
        }
        Fastmate.lastUnreadCounts = json;
        window.webkit.messageHandlers.UnreadCounts.postMessage(message);
    },

    notifications: {}, // notification ID -> the page's Notification object, until clicked or closed

    // Called by the app when the user clicks a notification: runs the page's click handlers
    // (onclick and addEventListener('click')), which open the e-mail
    handleNotificationClick: function(id) {
        var notification = Fastmate.notifications[id];
        delete Fastmate.notifications[id];
        if (notification) {
            notification.dispatchEvent(new Event("click", { cancelable: true }));
        }
    },
    
    adjustV67Width: function() {
        document.getElementById("v67").style.maxWidth = "100%";
    },

    // Fastmail's DOM changes constantly (the message list adds and removes rows as it scrolls).
    // Tell the app once the page has been quiet for 300 ms, at most 2 s after the first change,
    // and never mid-scroll: this work runs on the main thread and makes WebKit's scrolling hitch.
    documentDidChangeTimer: null,
    documentDidChangeFirstTime: 0,
    lastScrollTime: -Infinity,

    isScrolling: function() {
        return performance.now() - Fastmate.lastScrollTime < 300;
    },

    documentDidChange: function() {
        var now = performance.now();
        if (Fastmate.documentDidChangeTimer === null) {
            Fastmate.documentDidChangeFirstTime = now;
        } else if (now - Fastmate.documentDidChangeFirstTime >= 2000) {
            return; // Past the 2 s limit: let the pending timer fire instead of pushing it back
        } else {
            clearTimeout(Fastmate.documentDidChangeTimer);
        }
        var delay = Fastmate.isScrolling() ? 300 : Math.min(300, Fastmate.documentDidChangeFirstTime + 2000 - now);
        Fastmate.documentDidChangeTimer = setTimeout(Fastmate.documentDidChangeTimerFired, delay);
    },

    documentDidChangeTimerFired: function() {
        if (Fastmate.isScrolling()) {
            Fastmate.documentDidChangeTimer = setTimeout(Fastmate.documentDidChangeTimerFired, 300);
            return;
        }
        Fastmate.documentDidChangeTimer = null;
        window.webkit.messageHandlers.DocumentDidChange.postMessage(null);
        Fastmate.sendUnreadCountsIfChanged();
        Fastmate.addLinkMouseListeners();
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
 gets a Notification-like object whose onclick/addEventListener handlers run when the
 user clicks the notification in Notification Center, and whose close() removes it.

 Permission always reads as granted: whether notifications show is up to macOS's
 notification settings for Fastmate.
*/
(function() {
    // IDs must stay unique across page reloads, because delivered notifications outlive the page
    var idPrefix = Date.now().toString(36) + "-";
    var nextID = 0;

    // A stand-in for the page's Notification objects. It isn't a real WebKit Notification: WKWebView has no
    // notification permission, so a real one would fire an "error" event at the page right after creation.
    class FastmateNotification extends EventTarget {
        constructor(title, options) {
            super();
            if (arguments.length === 0) {
                throw new TypeError("Failed to construct 'Notification': 1 argument required, but only 0 present.");
            }
            options = options || {};
            var id = idPrefix + (++nextID);
            Object.defineProperty(this, "_fastmateID", { value: id });
            this.title = String(title);
            this.body = options.body != null ? String(options.body) : "";
            this.icon = options.icon != null ? String(options.icon) : "";
            this.tag = options.tag != null ? String(options.tag) : "";
            this.data = options.data !== undefined ? options.data : null;
            this.dir = options.dir || "auto";
            this.lang = options.lang || "";
            this.silent = options.silent != null ? Boolean(options.silent) : null;
            this.requireInteraction = Boolean(options.requireInteraction);

            Fastmate.notifications[id] = this;
            // Fastmail rarely closes its notifications; keep only the most recent ones clickable
            var ids = Object.keys(Fastmate.notifications);
            for (var i = 0; i < ids.length - 50; ++i) {
                delete Fastmate.notifications[ids[i]];
            }

            window.webkit.messageHandlers.Notification.postMessage(JSON.stringify({
                "title": this.title,
                "options": { "body": this.body },
                "notificationID": id
            }));

            var notification = this;
            setTimeout(function() { notification.dispatchEvent(new Event("show")); }, 0);
        }

        close() {
            var id = this._fastmateID;
            if (this._fastmateClosed) {
                return;
            }
            Object.defineProperty(this, "_fastmateClosed", { value: true });
            delete Fastmate.notifications[id];
            window.webkit.messageHandlers.NotificationClose.postMessage(id);
            this.dispatchEvent(new Event("close"));
        }

        static get permission() { return "granted"; }
        static get maxActions() { return 0; }
        static requestPermission(callback) {
            if (typeof callback === "function") {
                callback("granted");
            }
            return Promise.resolve("granted");
        }
    }

    // onclick, onshow, onclose and onerror behave like event handler properties: they run on dispatchEvent
    ["click", "show", "close", "error"].forEach(function(type) {
        var handlers = new WeakMap();
        Object.defineProperty(FastmateNotification.prototype, "on" + type, {
            get: function() {
                var entry = handlers.get(this);
                return entry ? entry.handler : null;
            },
            set: function(handler) {
                var previous = handlers.get(this);
                if (previous) {
                    this.removeEventListener(type, previous.listener);
                    handlers.delete(this);
                }
                if (typeof handler === "function") {
                    var listener = function(event) {
                        // As in browsers, returning false from an onX handler cancels the event
                        if (handler.call(this, event) === false) {
                            event.preventDefault();
                        }
                    };
                    handlers.set(this, { handler: handler, listener: listener });
                    this.addEventListener(type, listener);
                }
            },
            configurable: true,
            enumerable: true
        });
    });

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
// Scroll events don't bubble, so listen in the capture phase to see any element scrolling.
// Passive, so WebKit can keep scrolling off the main thread.
document.addEventListener('scroll', function() { Fastmate.lastScrollTime = performance.now(); }, { capture: true, passive: true });
setInterval(function() {
    if (!Fastmate.isScrolling()) {
        Fastmate.sendUnreadCountsIfChanged();
    }
}, 2000);
