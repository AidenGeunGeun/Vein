// The person in front of the Mac: what they see of it and what they do with their hands. person.py asks for one thing after the other
// over a socket and gets an answer in words, with the path of a picture. A place in a picture is a point of the pretended screen, on
// which the menu bar lies over Vein's window.
#import "person.h"
#import <QuartzCore/QuartzCore.h>
#include <sys/socket.h>
#include <sys/un.h>

@interface NSApplication (Person)
- (void)_setKeyWindow:(NSWindow *)window;
@end

/// Of a program's own windows it needs no permission. Apple's headers hide it since macOS 15.
extern CGImageRef CGWindowListCreateImage_(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption) __asm__("_CGWindowListCreateImage");

static const CGFloat BAR = 26, ROW = 24;

/// The part of the real screen that the windows take. It stays when they are closed, or only a small one is left.
static NSRect ground;
/// Menus that are open, each with its corner on the pretended screen. The first hangs from the bar or lies under the pointer.
static NSMutableArray<NSArray *> *menus;
/// What the menu under the pointer belongs to.
static NSView *asked;
static NSPoint pointer;
/// Whether the pointer has been there for so long that macOS shows a tip.
static BOOL rests;
static NSMutableArray<NSTrackingArea *> *under;

static void on_main(void (^what)(void)) { dispatch_sync(dispatch_get_main_queue(), what); }
static NSSize screen(void) { return NSMakeSize(NSWidth(ground), NSHeight(ground) + BAR); }

// What lies over the windows. Drawing it and hitting it share where it is.

static NSDictionary *style(CGFloat size, BOOL strong, NSColor *color) { return @{NSFontAttributeName: strong ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size], NSForegroundColorAttributeName: color}; }
static NSColor *ink(BOOL on) { return [NSColor colorWithWhite:on ? 0 : 0.68 alpha:1]; }
static void sheet(NSRect at, CGFloat corners) {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:at xRadius:corners yRadius:corners];
    [[NSColor colorWithWhite:0.97 alpha:1] setFill], [[NSColor colorWithWhite:0.6 alpha:1] setStroke];
    [p fill], [p stroke];
}

static void each_title(void (^tell)(NSMenuItem *, NSRect)) {
    CGFloat x = 14;
    for (NSMenuItem *i in NSApp.mainMenu.itemArray) {
        CGFloat wide = [i.submenu.title sizeWithAttributes:style(13, YES, ink(YES))].width + 20;
        tell(i, NSMakeRect(x, 0, wide, BAR));
        x += wide;
    }
}

static NSString *keys(NSMenuItem *i) {
    if (!i.keyEquivalent.length) return i.submenu ? @"›" : @"";
    NSEventModifierFlags f = i.keyEquivalentModifierMask;
    BOOL capital = ![i.keyEquivalent isEqual:i.keyEquivalent.lowercaseString];
    return [NSString stringWithFormat:@"%@%@%@%@%@", f & NSEventModifierFlagControl ? @"⌃" : @"", f & NSEventModifierFlagOption ? @"⌥" : @"", capital || f & NSEventModifierFlagShift ? @"⇧" : @"",
                                      f & NSEventModifierFlagCommand ? @"⌘" : @"", [i.keyEquivalent isEqual:@"\b"] ? @"⌫" : i.keyEquivalent.uppercaseString];
}
static NSRect each_row(NSArray *open, void (^tell)(NSMenuItem *, NSRect)) {
    NSMenu *m = open[0];
    NSPoint at = [open[1] pointValue];
    CGFloat wide = 0, y = at.y + 5;
    for (NSMenuItem *i in m.itemArray) wide = MAX(wide, [i.title sizeWithAttributes:style(13, NO, ink(YES))].width + [keys(i) sizeWithAttributes:style(13, NO, ink(YES))].width + 70);
    for (NSMenuItem *i in m.itemArray) {
        if (i.hidden || i.alternate) continue;
        CGFloat high = i.separatorItem ? 11 : ROW;
        if (tell) tell(i, NSMakeRect(at.x, y, wide, high));
        y += high;
    }
    return NSMakeRect(at.x, at.y, wide, y + 5 - at.y);
}

/// The place of the question that macOS asks, or of the panel for files, and of its two buttons.
static NSRect box(void) { return NSMakeRect(screen().width / 2 - 180, 150, 360, 230); }
static NSRect button(BOOL yes) { return NSMakeRect(NSMinX(box()) + (yes ? 184 : 16), NSMaxY(box()) - 46, 160, 30); }

static void draw_box(NSString *text, NSString *reason, NSString *no, NSString *yes) {
    sheet(box(), 12);
    [text drawInRect:NSMakeRect(NSMinX(box()) + 16, NSMinY(box()) + 14, 328, 50) withAttributes:style(14, YES, ink(YES))];
    [reason drawInRect:NSMakeRect(NSMinX(box()) + 16, NSMinY(box()) + 68, 328, 110) withAttributes:style(12, NO, ink(YES))];
    for (int i = 0; i < 2; i++) {
        NSString *title = i ? yes : no;
        if (!title.length) continue;
        sheet(button(i), 8);
        NSSize s = [title sizeWithAttributes:style(13, NO, ink(YES))];
        [title drawAtPoint:NSMakePoint(NSMidX(button(i)) - s.width / 2, NSMidY(button(i)) - s.height / 2) withAttributes:style(13, NO, ink(YES))];
    }
}

static BOOL opens(void) { return [panel isKindOfClass:NSOpenPanel.class]; }
/// The person is done with the panel for a file's name. Like that of macOS it adds the ending, and asks before it gives the place of another file.
static void save(void) {
    NSString *name = panel.nameFieldStringValue, *ending = panel.allowedContentTypes.firstObject.preferredFilenameExtension;
    if ([name.pathExtension caseInsensitiveCompare:ending]) name = [name stringByAppendingPathExtension:ending];
    NSURL *file = [[NSURL fileURLWithPath:given(@"HOME")] URLByAppendingPathComponent:[@"Documents" stringByAppendingPathComponent:name]];
    [NSFileManager.defaultManager createDirectoryAtURL:file.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (![NSFileManager.defaultManager fileExistsAtPath:file.path]) { chosen = @[file]; return; }
    Question *q = [Question new];
    q.text = [NSString stringWithFormat:@"“%@” already exists. Do you want to replace it?", name], q.reason = @"Replacing it will overwrite its current contents.", q.no = @"Cancel", q.yes = @"Replace";
    q.answered = ^(BOOL yes) { if (yes) chosen = @[file]; };
    [questions addObject:q];
}

static NSView *view_at(NSPoint p);
static void draw_over(void) {
    [[NSColor colorWithWhite:0.93 alpha:1] setFill];
    NSRectFill(NSMakeRect(0, 0, screen().width, BAR));
    each_title(^(NSMenuItem *i, NSRect at) { [i.submenu.title drawAtPoint:NSMakePoint(NSMinX(at) + 10, 5) withAttributes:style(13, i == NSApp.mainMenu.itemArray.firstObject, ink(YES))]; });
    for (NSArray *open in menus) {
        sheet(each_row(open, nil), 8);
        each_row(open, ^(NSMenuItem *i, NSRect at) {
            if (i.separatorItem) { [ink(NO) setFill]; return NSRectFill(NSMakeRect(NSMinX(at) + 12, NSMidY(at), NSWidth(at) - 24, 0.5)); }
            NSDictionary *look = style(13, NO, ink(i.enabled));
            if (i.state) [@"✓" drawAtPoint:NSMakePoint(NSMinX(at) + 9, NSMinY(at) + 4) withAttributes:look];
            [i.title drawAtPoint:NSMakePoint(NSMinX(at) + 25, NSMinY(at) + 4) withAttributes:look];
            [keys(i) drawAtPoint:NSMakePoint(NSMaxX(at) - 14 - [keys(i) sizeWithAttributes:look].width, NSMinY(at) + 4) withAttributes:look];
        });
    }
    NSString *tip;
    for (NSView *v = rests && !menus.count ? view_at(pointer) : nil; v && !tip.length; v = v.superview) tip = v.toolTip;
    if (tip.length) {
        NSSize s = [tip sizeWithAttributes:style(12, NO, ink(YES))];
        NSRect at = NSMakeRect(MIN(pointer.x, screen().width - s.width - 14), MIN(pointer.y + 18, screen().height - 24), s.width + 12, 22);
        sheet(at, 4);
        [tip drawAtPoint:NSMakePoint(NSMinX(at) + 6, NSMinY(at) + 3) withAttributes:style(12, NO, ink(YES))];
    }
    Question *q = questions.firstObject;
    if (q) draw_box(q.text, q.reason, q.no, q.yes);
    else if (opens()) draw_box(@"Open", @"The Finder’s panel, in which one chooses files.\n(person choose FILE)", @"Cancel", @"");
    else if (panel) draw_box([@"Save As: " stringByAppendingString:panel.nameFieldStringValue], @"The Finder’s panel, in which one names a file in Documents.\n(person type NAME)", @"Cancel", @"Save");
}

static NSBitmapImageRep *bitmap(NSSize size, int scale) {
    NSBitmapImageRep *b = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:size.width * scale pixelsHigh:size.height * scale bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                                                              colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    b.size = size;
    return b;
}

/// The pretended screen as it is now, with two pixels for each point.
static NSBitmapImageRep *look(void) {
    NSMutableArray *windows = [NSMutableArray new];
    on_main(^{
        NSRect all = NSZeroRect;
        for (NSWindow *w in in_sight().reverseObjectEnumerator) [windows addObject:@[@(w.windowNumber), @(w.frame)]], all = NSUnionRect(all, w.frame);
        ground = NSWidth(all) < 600 || NSHeight(all) < 400 ? NSUnionRect(ground, all) : all;
        if (NSIsEmptyRect(ground)) ground = NSMakeRect(0, 0, 1080, 700);
    });
    NSBitmapImageRep *picture = bitmap(screen(), 2);
    // Pictures of the windows are taken here, so that nothing in them waits for that.
    NSMutableArray *images = [NSMutableArray new];
    for (NSArray *w in windows) [images addObject:CFBridgingRelease(CGWindowListCreateImage_(CGRectNull, kCGWindowListOptionIncludingWindow, [w[0] unsignedIntValue], kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution)) ?: NSNull.null];
    on_main(^{
        NSGraphicsContext *onto = [NSGraphicsContext graphicsContextWithBitmapImageRep:picture];
        CGContextRef c = onto.CGContext;
        CGContextSetGrayFillColor(c, 0.75, 1);
        CGContextFillRect(c, CGRectMake(0, 0, screen().width, screen().height));
        // White windows over each other have no other edge.
        CGContextSetShadow(c, CGSizeMake(0, -8), 24);
        for (NSUInteger i = 0; i < images.count; i++) {
            if (images[i] != NSNull.null) CGContextDrawImage(c, NSOffsetRect([windows[i][1] rectValue], -NSMinX(ground), -NSMinY(ground)), (__bridge CGImageRef)images[i]);
        }
        CGContextSetShadow(c, CGSizeZero, 0);
        CGContextTranslateCTM(c, 0, screen().height);
        CGContextScaleCTM(c, 1, -1);
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:YES];
        draw_over();
        NSGraphicsContext.currentContext = nil;
    });
    return picture;
}

static NSBitmapImageRep *canvas(NSSize size, void (^draw)(void)) {
    NSBitmapImageRep *to = bitmap(size, 1);
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:to];
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    [NSColor.whiteColor setFill];
    NSRectFill(NSMakeRect(0, 0, size.width, size.height));
    draw();
    NSGraphicsContext.currentContext = nil;
    return to;
}

/// The part of the screen in which one would see that something is different.
static NSRect changed(NSBitmapImageRep *a, NSBitmapImageRep *b) {
    if (!NSEqualSizes(a.size, b.size)) return (NSRect){NSZeroPoint, a.size};
    NSInteger left = NSIntegerMax, right = -1, top = NSIntegerMax, bottom = -1;
    for (NSInteger y = 0; y < a.pixelsHigh; y += 2) {
        const unsigned char *one = a.bitmapData + y * a.bytesPerRow, *two = b.bitmapData + y * b.bytesPerRow;
        for (NSInteger x = 0; x < a.pixelsWide; x += 2) {
            if (abs(one[4 * x] - two[4 * x]) + abs(one[4 * x + 1] - two[4 * x + 1]) < 40) continue;
            left = MIN(left, x / 2), right = MAX(right, x / 2), top = MIN(top, y / 2), bottom = MAX(bottom, y / 2);
        }
    }
    return right < 0 ? NSZeroRect : NSMakeRect(left, a.size.height - bottom - 1, right - left + 1, bottom - top + 1);
}

/// Looks at each of these seconds from now on and returns the path of one picture: large the last moment, and small below it those
/// before that were different.
static NSString *watch(NSArray<NSNumber *> *seconds) {
    NSDate *start = NSDate.date;
    NSMutableArray<NSArray *> *seen = [NSMutableArray new];
    for (NSNumber *s in seconds) {
        [NSThread sleepUntilDate:[start dateByAddingTimeInterval:s.doubleValue]];
        NSBitmapImageRep *now = look();
        if (!seen.count || !NSIsEmptyRect(changed(seen.lastObject[1], now))) [seen addObject:@[s, now]]; else seen[seen.count - 1] = @[seen.lastObject[0], now];
    }
    NSBitmapImageRep *last = seen.lastObject[1];
    NSSize whole = last.size;
    [seen removeLastObject];
    CGFloat wide = whole.width / 3, high = whole.height / 3 + 16;
    NSSize size = NSMakeSize(whole.width, whole.height + ceil(seen.count / 3.0) * high);
    NSBitmapImageRep *picture = canvas(size, ^{
        [last drawInRect:NSMakeRect(0, size.height - whole.height, whole.width, whole.height)];
        for (NSUInteger i = 0; i < seen.count; i++) {
            NSBitmapImageRep *then = seen[i][1];
            NSRect to = NSMakeRect(i % 3 * wide + 2, size.height - whole.height - (i / 3 + 1) * high, wide - 4, high - 16), from = {NSZeroPoint, then.size};
            NSString *when = [NSString stringWithFormat:@"after %.1f s", [seen[i][0] doubleValue]];
            // A small thing that was different would be lost in a small picture, so of the screen only the part around it is shown.
            NSRect other = changed(then, last);
            if (!NSIsEmptyRect(other) && NSWidth(other) < NSWidth(to) && NSHeight(other) < NSHeight(to)) {
                from = NSMakeRect(MAX(0, MIN(NSMidX(other) - NSWidth(to) / 2, whole.width - NSWidth(to))), MAX(0, MIN(NSMidY(other) - NSHeight(to) / 2, whole.height - NSHeight(to))), NSWidth(to), NSHeight(to));
                when = [when stringByAppendingFormat:@", around %.0f %.0f", NSMidX(other), whole.height - NSMidY(other)];
            }
            [then drawInRect:to fromRect:from operation:NSCompositingOperationCopy fraction:1 respectFlipped:NO hints:nil];
            [when drawAtPoint:NSMakePoint(NSMinX(to) + 2, NSMaxY(to) + 1) withAttributes:style(11, NO, ink(YES))];
        }
    });
    // Never the same name twice: programs that show pictures keep the old one for a name.
    NSString *path = [given(@"PICTURES") stringByAppendingFormat:@"/%.0f.png", NSDate.date.timeIntervalSince1970 * 1000];
    BOOL saved = [[picture representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
    return saved ? path : [@"There is no picture, because this could not be written: " stringByAppendingString:path];
}

// Hands. A gesture is in the queue as a whole before AppKit begins to follow it.

static NSWindow *window_at(NSPoint p, NSPoint *inside) {
    NSPoint real = NSMakePoint(NSMinX(ground) + p.x, NSMinY(ground) + screen().height - p.y);
    for (NSWindow *w in in_sight()) {
        if (NSPointInRect(real, w.frame)) { *inside = [w convertPointFromScreen:real]; return w; }
    }
    return nil;
}
static NSEvent *mouse(NSEventType type, NSPoint p, NSInteger clicks) {
    NSPoint at = NSZeroPoint;
    NSWindow *w = window_at(p, &at);
    return [NSEvent mouseEventWithType:type location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:clicks pressure:1];
}
static NSView *view_at(NSPoint p) {
    NSPoint at;
    NSView *frame = window_at(p, &at).contentView.superview;
    return [frame hitTest:at];
}

/// macOS tells only the app in front where the pointer is, so the buttons hear it from here.
static void point(NSPoint p) {
    NSMutableArray *now = [NSMutableArray new];
    for (NSView *v = view_at(p); v; v = v.superview) for (NSTrackingArea *a in v.trackingAreas) if (a.owner == v && a.options & NSTrackingMouseEnteredAndExited) [now addObject:a];
    NSEvent *(^crossing)(NSEventType) = ^(NSEventType type) { return [NSEvent enterExitEventWithType:type location:NSZeroPoint modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:front().windowNumber context:nil eventNumber:0 trackingNumber:0 userData:nil]; };
    for (NSTrackingArea *a in under) if (![now containsObject:a]) [a.owner mouseExited:crossing(NSEventTypeMouseExited)];
    for (NSTrackingArea *a in now) if (![under containsObject:a]) [a.owner mouseEntered:crossing(NSEventTypeMouseEntered)];
    under = now, pointer = p, rests = NO;
}

static void open_menu(NSMenu *m, NSPoint at) {
    if ([m.delegate respondsToSelector:@selector(menuNeedsUpdate:)]) [m.delegate menuNeedsUpdate:m];
    [m update];
    NSRect r = each_row(@[m, @(at)], nil);
    at.x = MAX(0, MIN(at.x, screen().width - NSWidth(r))), at.y = MAX(BAR, MIN(at.y, screen().height - NSHeight(r)));
    [menus addObject:@[m, @(at)]];
}

/// A list keeps in mind which row was asked for its menu, until AppKit has closed that. A press beside all rows makes it forget,
/// but in a text it would select another word.
static void close_menus(void) {
    [menus removeAllObjects];
    if ([asked isKindOfClass:NSTableView.class]) [asked menuForEvent:[NSEvent mouseEventWithType:NSEventTypeRightMouseDown location:NSMakePoint(-1e4, -1e4) modifierFlags:0 timestamp:0 windowNumber:asked.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
    asked = nil;
}

static void click(NSPoint p, NSString *how) {
    point(p);
    BOOL hover = [how isEqual:@"hover"];
    if (hover && !menus.count) return;
    Question *q = questions.firstObject;
    if (!hover && (q || panel) && NSPointInRect(p, box())) {
        BOOL yes = NSPointInRect(p, button(YES));
        if (!yes && !NSPointInRect(p, button(NO))) return;
        if (!q) { if (!yes) chosen = @[]; else if (!opens()) save(); return; }
        [questions removeObject:q];
        return q.answered(yes);
    }
    if (q.alert || panel) return;
    if (menus.count) {
        __block NSMenuItem *hit;
        __block NSRect row;
        BOOL inside = NO;
        for (NSArray *open in menus) inside |= NSPointInRect(p, each_row(open, ^(NSMenuItem *i, NSRect at) { if (NSPointInRect(p, at)) hit = i, row = at; }));
        if (hit) while (menus.count && menus.lastObject.firstObject != hit.menu) [menus removeLastObject];
        if (hit.submenu && hit.enabled) return open_menu(hit.submenu, NSMakePoint(NSMaxX(row) - 4, NSMinY(row)));
        if (hover || (inside && (!hit.enabled || hit.separatorItem))) return;
        if (hit) [hit.menu performActionForItemAtIndex:[hit.menu indexOfItem:hit]];
        close_menus();
        if (inside || p.y >= BAR) return;
    }
    if (p.y < BAR) return each_title(^(NSMenuItem *i, NSRect at) { if (NSPointInRect(p, at)) open_menu(i.submenu, NSMakePoint(NSMinX(at), BAR)); });
    if ([how isEqual:@"right-click"]) {
        NSEvent *e = mouse(NSEventTypeRightMouseDown, p, 1);
        NSMenu *m;
        for (NSView *v = view_at(p); v && !m; v = v.superview) m = [v menuForEvent:e], asked = v;
        if (m) open_menu(m, p);
        return;
    }
    NSWindow *w = window_at(p, &(NSPoint){0});
    if (w.canBecomeKeyWindow && w != front()) {
        // The first click only brings a window to the front, except on what takes it as well.
        [w makeKeyAndOrderFront:nil];
        if (![view_at(p) acceptsFirstMouse:mouse(NSEventTypeLeftMouseDown, p, 1)]) return;
    }
    for (int n = 1; n <= ([how isEqual:@"double-click"] ? 2 : 1); n++) [NSApp postEvent:mouse(NSEventTypeLeftMouseDown, p, n) atStart:NO], [NSApp postEvent:mouse(NSEventTypeLeftMouseUp, p, n) atStart:NO];
}

/// The field in which the person types. It gets text straight, because it may be in a language that the keys here don't have.
static NSTextView *field(void) {
    NSTextView *t = (NSTextView *)front().firstResponder;
    return [t isKindOfClass:NSTextView.class] && t.editable ? t : nil;
}

static void press(NSString *character, NSEventModifierFlags with, unsigned short code) {
    // Where a window closes, macOS gives the keys to the next one only in the app that is in front, and this one never is.
    [NSApp _setKeyWindow:front()];
    for (NSNumber *type in @[@(NSEventTypeKeyDown), @(NSEventTypeKeyUp)]) {
        [NSApp postEvent:[NSEvent keyEventWithType:type.unsignedIntegerValue location:NSZeroPoint modifierFlags:with timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:front().windowNumber context:nil
                                        characters:character charactersIgnoringModifiers:character isARepeat:NO keyCode:code] atStart:NO];
    }
}
/// `keys` are such as cmd+shift+f, return or left.
static NSString *press_named(NSString *keys) {
    NSDictionary *held = @{@"cmd": @(NSEventModifierFlagCommand), @"shift": @(NSEventModifierFlagShift), @"alt": @(NSEventModifierFlagOption), @"ctrl": @(NSEventModifierFlagControl)};
    NSDictionary *named = @{@"return": @[@"\r", @36], @"tab": @[@"\t", @48], @"space": @[@" ", @49], @"delete": @[@"\x7f", @51], @"escape": @[@"\e", @53],
                            @"left": @[@"\uF702", @123], @"right": @[@"\uF703", @124], @"down": @[@"\uF701", @125], @"up": @[@"\uF700", @126]};
    NSArray<NSString *> *parts = [keys.lowercaseString componentsSeparatedByString:@"+"];
    NSEventModifierFlags with = 0;
    for (NSUInteger i = 0; i + 1 < parts.count; i++) { if (!held[parts[i]]) return [parts[i] stringByAppendingString:@" is no key that can be held"]; with |= [held[parts[i]] unsignedIntegerValue]; }
    NSArray *key = named[parts.lastObject] ?: parts.lastObject.length == 1 ? @[parts.lastObject, @0] : nil;
    if (!key) return [NSString stringWithFormat:@"%@ is no key. There are single characters and %@", parts.lastObject, [named.allKeys componentsJoinedByString:@", "]];
    if (menus.count) { if ([parts.lastObject isEqual:@"escape"]) close_menus(); return nil; }
    BOOL leaves = [parts.lastObject isEqual:@"escape"], enters = [parts.lastObject isEqual:@"return"];
    Question *q = questions.firstObject;
    if (q.alert || (q && panel)) {
        // Return presses nothing where Vein took that key from the first button.
        if (enters && q.alert.buttons.count && ![q.alert.buttons[0].keyEquivalent isEqual:@"\r"]) return nil;
        if (leaves || enters) { [questions removeObject:q]; q.answered(enters); }
        return nil;
    }
    if (panel) { if (leaves) chosen = @[]; else if (enters && !opens()) save(); return nil; }
    NSString *character = with & NSEventModifierFlagShift ? [key[0] uppercaseString] : key[0];
    // As the menus know it. A key that is really pressed is that by itself.
    if (with & NSEventModifierFlagCommand && [key[1] intValue] == 51) character = @"\b";
    press(character, with | ([key[1] intValue] >= 123 ? NSEventModifierFlagFunction | NSEventModifierFlagNumericPad : 0), [key[1] unsignedShortValue]);
    return nil;
}

/// A file from the Finder, for as long as it is over the window.
@interface Dragged : NSObject
@property NSPasteboard *draggingPasteboard;
@end
@implementation Dragged
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy; }
- (NSPoint)draggingLocation { return NSZeroPoint; }
- (NSWindow *)draggingDestinationWindow { return front(); }
@end

static NSString *drop(NSArray<NSString *> *files) {
    __block id<NSDraggingDestination> window;
    Dragged *d = [Dragged new];
    on_main(^{
        NSMutableArray *urls = [NSMutableArray new];
        for (NSString *f in files) [urls addObject:[NSURL fileURLWithPath:f]];
        d.draggingPasteboard = [NSPasteboard pasteboardWithName:NSPasteboardNameDrag];
        [d.draggingPasteboard clearContents];
        [d.draggingPasteboard writeObjects:urls];
        for (NSWindow *w in in_sight()) if (!panel && !window && [w.delegate respondsToSelector:@selector(performDragOperation:)]) window = (id)w.delegate;
        if ([window draggingEntered:(id)d] == NSDragOperationNone) window = nil;
    });
    if (!window) return @"There is nothing that takes it";
    [NSThread sleepForTimeInterval:0.7];
    NSString *over = watch(@[@0]);
    on_main(^{ [window performDragOperation:(id)d]; });
    notice([@"How it looked with the file over the window: " stringByAppendingString:over]);
    return nil;
}

static NSString *choose(NSArray<NSString *> *files) {
    if (!opens()) return @"Nothing asks for a file";
    NSMutableArray *urls = [NSMutableArray new];
    for (NSString *f in files) {
        UTType *type = [UTType typeWithFilenameExtension:f.pathExtension];
        BOOL takes = NO;
        for (UTType *t in panel.allowedContentTypes) takes |= [type conformsToType:t];
        if (!takes) return [f.lastPathComponent stringByAppendingString:@" is grey in the panel and cannot be chosen"];
        [urls addObject:[NSURL fileURLWithPath:f]];
    }
    on_main(^{ chosen = urls; });
    return nil;
}

/// A window that is not really in front keeps a press that a drag follows to itself, so the view gets them from here. One that
/// follows the pointer by itself takes them out of the queue, and the others are told of each.
static void drag(NSPoint from, NSPoint to) {
    point(from);
    NSView *v = view_at(from);
    for (int i = 1; i <= 8; i++) [NSApp postEvent:mouse(NSEventTypeLeftMouseDragged, NSMakePoint(from.x + (to.x - from.x) * i / 8, from.y + (to.y - from.y) * i / 8), 1) atStart:NO];
    [NSApp postEvent:mouse(NSEventTypeLeftMouseUp, to, 1) atStart:NO];
    if (v.acceptsFirstResponder) [v.window makeFirstResponder:v];
    [v mouseDown:mouse(NSEventTypeLeftMouseDown, from, 1)];
    NSEvent *e;
    while ((e = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES])) e.type == NSEventTypeLeftMouseUp ? [v mouseUp:e] : [v mouseDragged:e];
    point(to);
}

/// What VoiceOver finds in the windows, each thing below the one that holds it.
static void hear(id thing, int deep, NSMutableString *to) {
    NSMutableArray *says = [NSMutableArray new];
    for (NSString *what in @[@"accessibilityLabel", @"accessibilityTitle", @"accessibilityValue", @"accessibilityHelp"]) {
        id said = [thing respondsToSelector:NSSelectorFromString(what)] ? [thing valueForKey:what] : nil;
        NSString *words = said ? [NSString stringWithFormat:@"%@", said] : @"";
        if (words.length && ![says containsObject:words]) [says addObject:words];
    }
    BOOL counts = says.count && [thing respondsToSelector:@selector(accessibilityRole)];
    if (counts) [to appendFormat:@"%*s%@: %@%@\n", deep * 2, "", NSAccessibilityRoleDescriptionForUIElement(thing) ?: [thing accessibilityRole], [says componentsJoinedByString:@", "], [thing isAccessibilityEnabled] ? @"" : @" (dimmed)"];
    if ([thing respondsToSelector:@selector(accessibilityChildren)]) for (id child in NSAccessibilityUnignoredChildren([thing accessibilityChildren] ?: @[])) hear(child, deep + counts, to);
}

/// Does what the person does, and returns what stands in its way.
static NSString *act(NSString *what, NSArray<NSString *> *words) {
    if ([@[@"look", @"watch", @"wait"] containsObject:what]) return nil;
    if ([what isEqual:@"drop"]) return drop(words);
    if ([what isEqual:@"choose"]) return choose(words);
    __block NSString *problem;
    if ([what hasSuffix:@"plug"]) return plug(words[0], [what isEqual:@"plug"]) ? nil : @"There is no such microphone";
    if ([what isEqual:@"lid"]) return lid([words[0] isEqual:@"shut"]), nil;
    if ([what isEqual:@"deafen"]) return deafen(), nil;
    if ([@[@"click", @"double-click", @"right-click", @"hover"] containsObject:what]) {
        NSPoint p = NSMakePoint(words[0].doubleValue, words[1].doubleValue);
        on_main(^{ click(p, what); });
        if (![what isEqual:@"hover"]) return nil;
        // macOS shows a tip only when the pointer has rested.
        [NSThread sleepForTimeInterval:1.5];
        on_main(^{ rests = YES; });
        return nil;
    }
    on_main(^{
        double n[4] = {0};
        for (NSUInteger i = 0; i < MIN(words.count, 4); i++) n[i] = words[i].doubleValue;
        NSPoint p = NSMakePoint(n[0], n[1]);
        if ([what isEqual:@"open"]) [NSApp.delegate applicationShouldHandleReopen:NSApp hasVisibleWindows:front() != nil];
        else if ([what isEqual:@"press"]) problem = press_named(words[0]);
        else if ([what isEqual:@"type"]) {
            if (panel && !opens() && !questions.count) panel.nameFieldStringValue = words[0];
            if (panel || questions.firstObject.alert) return;
            if (field()) [field() insertText:words[0] replacementRange:NSMakeRange(NSNotFound, 0)];
            else [words[0] enumerateSubstringsInRange:NSMakeRange(0, words[0].length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *c, NSRange r, NSRange e, BOOL *end) { press(c, 0, [c isEqual:@" "] ? 49 : 0); }];
        } else if ([what isEqual:@"drag"]) drag(p, NSMakePoint(n[2], n[3]));
        else if ([what isEqual:@"scroll"]) {
            CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, (int)-n[2]);
            [view_at(p) scrollWheel:[NSEvent eventWithCGEvent:e]];
            CFRelease(e);
            point(p);
        } else if ([what isEqual:@"resize"]) {
            NSWindow *w = front();
            NSRect f = w.frame;
            f.size = NSMakeSize(MAX(n[0], w.contentMinSize.width), MAX(n[1], w.contentMinSize.height));
            f.origin.y = NSMaxY(w.frame) - f.size.height;
            [w setFrame:f display:YES];
        } else if ([what isEqual:@"play"] || [what isEqual:@"say"]) sounds([what isEqual:@"say"] ? Microphone : TheMac, [NSURL fileURLWithPath:words[0]]);
    });
    return problem;
}

static NSString *answer(NSString *what, NSArray<NSString *> *words) {
    __block NSMutableString *told = [NSMutableString new];
    if ([what isEqual:@"voiceover"]) { on_main(^{ for (NSWindow *w in in_sight()) hear(w, 0, told); }); return told; }
    if ([what isEqual:@"clipboard"]) { on_main(^{ [told appendString:[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] ?: @"The clipboard is empty"]; }); return told; }
    NSString *problem = act(what, words);
    if (problem) return problem;
    NSArray *seconds = @[@0.15, @0.5, @1, @2];
    if ([what isEqual:@"look"]) seconds = @[@0];
    if ([what isEqual:@"wait"]) seconds = @[@(words[0].doubleValue)];
    if ([what isEqual:@"watch"]) { NSMutableArray *s = [NSMutableArray new]; for (int i = 0; i < 6; i++) [s addObject:@(words[0].doubleValue * i / 5)]; seconds = s; }
    NSString *path = watch(seconds);
    for (NSString *n in noticed()) [told appendFormat:@"%@\n", n];
    [told appendString:path];
    return told;
}

static void listen_to_person(void) {
    struct sockaddr_un at = {.sun_family = AF_UNIX};
    strlcpy(at.sun_path, [given(@"HOME") stringByAppendingPathComponent:@"person"].fileSystemRepresentation, sizeof at.sun_path);
    unlink(at.sun_path);
    int all = socket(AF_UNIX, SOCK_STREAM, 0);
    bind(all, (struct sockaddr *)&at, sizeof at);
    listen(all, 4);
    // Not for the programs that Vein starts: as long as one of them has an end too, no answer is over.
    fcntl(all, F_SETFD, FD_CLOEXEC);
    for (;;) @autoreleasepool {
        int caller = accept(all, NULL, NULL);
        fcntl(caller, F_SETFD, FD_CLOEXEC);
        NSFileHandle *one = [[NSFileHandle alloc] initWithFileDescriptor:caller closeOnDealloc:YES];
        // The other end says one list and then shuts its side.
        NSArray<NSString *> *words = [NSJSONSerialization JSONObjectWithData:[one readDataToEndOfFile] options:0 error:nil];
        if (words.count) [one writeData:[answer(words[0], [words subarrayWithRange:NSMakeRange(1, words.count - 1)]) dataUsingEncoding:NSUTF8StringEncoding] error:nil];
    }
}

__attribute__((constructor)) static void sit_down(void) {
    // A menu that a button opens. It is chosen from later than Vein expects, which waits for no answer.
    instead(NSMenu.class, @selector(popUpMenuPositioningItem:atLocation:inView:), ^BOOL(NSMenu *m, NSMenuItem *over, NSPoint at, NSView *v) {
        NSPoint p = [v.window convertPointToScreen:[v convertPoint:at toView:nil]];
        open_menu(m, NSMakePoint(p.x - NSMinX(ground), NSMaxY(ground) + BAR - p.y - ROW * MAX(0, over ? [m indexOfItem:over] : 0)));
        return YES;
    });
    // Not in the programs that Vein starts.
    unsetenv("DYLD_INSERT_LIBRARIES");
    signal(SIGPIPE, SIG_IGN);
    menus = [NSMutableArray new], under = [NSMutableArray new];
    pretend();
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        dispatch_async(dispatch_get_global_queue(0, 0), ^{ listen_to_person(); });
    }];
}
