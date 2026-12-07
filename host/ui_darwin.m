// The host's interface on macOS: an icon in the menu bar with a panel under
// it, a setup window for the first run, and a frame around the screen while
// a device is connected.
//
// All state lives in the Go side. Once a second, and after every action, the
// interface asks for it as JSON (goState) and redraws what changed; what the
// user chooses goes back as a name and an argument (goAction).
#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <CoreText/CoreText.h>
#import <ServiceManagement/ServiceManagement.h>
#import <UserNotifications/UserNotifications.h>
#import "ui_darwin.h"

extern char *goState(void);
extern void goAction(char *name, char *arg);

static OSStatus hotKeyPressed(EventHandlerCallRef next, EventRef event, void *data);
static NSString *const kSignTitle = @"unafk session sign"; // unafk-capture leaves windows with this title out of the picture

static void act(NSString *name, NSString *arg) {
	goAction((char *)name.UTF8String, (char *)(arg ?: @"").UTF8String);
}

// ---- colours and type ------------------------------------------------------

static BOOL gDark = YES;

static NSColor *rgba(uint32_t v, CGFloat a) {
	return [NSColor colorWithSRGBRed:((v >> 16) & 0xff) / 255.0 green:((v >> 8) & 0xff) / 255.0 blue:(v & 0xff) / 255.0 alpha:a];
}
static NSColor *rgb(uint32_t v) { return rgba(v, 1); }
static NSColor *cPanel(void) { return gDark ? rgb(0x1A1A1A) : rgb(0xF4F4F1); }
static NSColor *cPanel2(void) { return gDark ? rgb(0x242424) : rgb(0xE8E8E4); }
static NSColor *cRule(void) { return gDark ? rgb(0x2F2F2F) : rgb(0xD9D9D4); }
static NSColor *cFg(void) { return gDark ? rgb(0xEDEDEA) : rgb(0x161616); }
static NSColor *cMuted(void) { return gDark ? rgb(0x8E8E8A) : rgb(0x6B6B67); }
static NSColor *cAccent(void) { return rgb(0xFF5C1A); }
static NSColor *cOk(void) { return rgb(0x8BD15A); }
static NSColor *cWarn(void) { return rgb(0xFFC81F); }
static NSColor *cErr(void) { return rgb(0xFF4B3E); }
static NSColor *cInk(void) { return rgb(0x161616); }

// Inter Tight and IBM Plex Mono ship inside the app; the system fonts stand in if they are missing.
static NSFont *sans(CGFloat size, int weight) {
	NSFontDescriptor *d = [NSFontDescriptor fontDescriptorWithFontAttributes:@{
		NSFontFamilyAttribute : @"Inter Tight",
		NSFontVariationAttribute : @{ @(0x77676874) : @(weight) }, // 'wght'
	}];
	NSFont *f = [NSFont fontWithDescriptor:d size:size];
	if (f && [f.familyName isEqualToString:@"Inter Tight"]) return f;
	return [NSFont systemFontOfSize:size weight:weight >= 600 ? NSFontWeightSemibold : weight >= 500 ? NSFontWeightMedium : NSFontWeightRegular];
}

static NSFont *mono(CGFloat size, BOOL bold) {
	NSFontDescriptor *d = [NSFontDescriptor fontDescriptorWithFontAttributes:@{
		NSFontFamilyAttribute : @"IBM Plex Mono",
		NSFontFaceAttribute : bold ? @"SemiBold" : @"Regular",
	}];
	NSFont *f = [NSFont fontWithDescriptor:d size:size];
	if (f && [f.familyName isEqualToString:@"IBM Plex Mono"]) return f;
	return [NSFont monospacedSystemFontOfSize:size weight:bold ? NSFontWeightSemibold : NSFontWeightRegular];
}

static NSTextField *text(NSString *s, NSFont *font, NSColor *color) {
	NSTextField *t = [NSTextField labelWithString:s ?: @""];
	t.font = font;
	t.textColor = color;
	t.selectable = NO;
	t.cell.wraps = YES;
	t.cell.scrollable = NO;
	t.maximumNumberOfLines = 0;
	return t;
}

// Small upper-case monospaced text: section labels, meta lines, buttons.
static NSAttributedString *capsString(NSString *s, CGFloat size, NSColor *color, BOOL bold) {
	return [[NSAttributedString alloc] initWithString:(s ?: @"").uppercaseString attributes:@{
		NSFontAttributeName : mono(size, bold), NSForegroundColorAttributeName : color, NSKernAttributeName : @(size * 0.06),
	}];
}

static NSTextField *caps(NSString *s, CGFloat size, NSColor *color, BOOL bold) {
	NSTextField *t = text(@"", mono(size, bold), color);
	t.attributedStringValue = capsString(s, size, color, bold);
	return t;
}

// Puts a label at (x, y), wrapped to width w. Returns its bottom edge.
static CGFloat place(NSView *parent, NSTextField *t, CGFloat x, CGFloat y, CGFloat w) {
	NSSize s = [t.cell cellSizeForBounds:NSMakeRect(0, 0, w, 10000)];
	t.frame = NSMakeRect(x, y, MIN(w, ceil(s.width)), ceil(s.height));
	[parent addSubview:t];
	return y + ceil(s.height);
}

static CGFloat widthOf(NSTextField *t) { return ceil([t.cell cellSizeForBounds:NSMakeRect(0, 0, 10000, 10000)].width); }

static NSString *clockText(NSInteger secs) {
	return secs >= 3600 ? [NSString stringWithFormat:@"%02ld:%02ld:%02ld", (long)secs / 3600, (long)(secs / 60) % 60, (long)secs % 60]
	                    : [NSString stringWithFormat:@"%02ld:%02ld", (long)secs / 60, (long)secs % 60];
}

static NSString *minutes(NSInteger secs) {
	return secs < 60 ? @"just now" : secs < 3600 ? [NSString stringWithFormat:@"%ld min", (long)secs / 60] : [NSString stringWithFormat:@"%ld h %ld min", (long)secs / 3600, (long)(secs / 60) % 60];
}

// ---- views -----------------------------------------------------------------

// A rectangle with a fill, an outline and, if it has an action, a click.
@interface Box : NSView
@property(strong) NSColor *fill, *stroke, *lit;
@property CGFloat radius, strokeWidth;
@property BOOL dashed, hot;
@property(copy) void (^onClick)(void);
@end

@implementation Box
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)drawRect:(NSRect)dirty {
	CGFloat sw = self.stroke ? (self.strokeWidth ?: 1) : 0;
	NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, sw / 2, sw / 2) xRadius:self.radius yRadius:self.radius];
	NSColor *fill = self.hot && self.lit ? self.lit : self.fill;
	if (fill) { [fill setFill]; [p fill]; }
	if (self.stroke) {
		p.lineWidth = sw;
		if (self.dashed) { CGFloat d[] = {4, 3}; [p setLineDash:d count:2 phase:0]; }
		[self.stroke setStroke];
		[p stroke];
	}
}
- (void)updateTrackingAreas {
	[super updateTrackingAreas];
	for (NSTrackingArea *a in self.trackingAreas.copy) [self removeTrackingArea:a];
	if (self.onClick && self.lit)
		[self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { self.hot = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { self.hot = NO; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)e { if (!self.onClick) [super mouseDown:e]; }
- (void)mouseUp:(NSEvent *)e {
	if (!self.onClick) { [super mouseUp:e]; return; }
	if (NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds)) self.onClick();
}
// A click anywhere on a button counts, also on the text inside it.
- (NSView *)hitTest:(NSPoint)p {
	NSView *v = [super hitTest:p];
	return (v && self.onClick) ? self : v;
}
@end

static Box *box(NSColor *fill, NSColor *stroke, CGFloat radius) {
	Box *b = [Box new];
	b.fill = fill;
	b.stroke = stroke;
	b.radius = radius;
	return b;
}

// A button: a box with centred upper-case text.
static Box *capsButton(NSString *title, CGFloat size, NSColor *fill, NSColor *stroke, NSColor *color, void (^onClick)(void)) {
	Box *b = box(fill, stroke, 2);
	NSTextField *t = caps(title, size, color, NO);
	CGFloat w = widthOf(t);
	b.frame = NSMakeRect(0, 0, w + 16, size + 13);
	place(b, t, 8, 5, w + 4);
	b.onClick = onClick;
	return b;
}

// An on/off switch: a small box with a square knob.
@interface Switch : Box
@property(nonatomic) BOOL on;
@end

@implementation Switch
- (void)drawRect:(NSRect)dirty {
	NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5) xRadius:2 yRadius:2];
	[(self.on ? cAccent() : cPanel2()) setFill];
	[p fill];
	if (!self.on) { [cRule() setStroke]; [p stroke]; }
	[(self.on ? cInk() : cMuted()) setFill];
	[[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(self.on ? 18 : 2, 2, 14, 14) xRadius:1 yRadius:1] fill];
}
@end

// The mark: a screen with an indicator light. The light is the state.
// kind: 0 ready, 1 session, 2 attention, 3 paused.
static void drawMark(int kind, NSColor *fg) {
	NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(1.75, 2.75, 12.5, 8.5) xRadius:1.5 yRadius:1.5];
	body.lineWidth = 1.5;
	if (kind == 1) {
		[cAccent() setFill];
		[[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(1, 2, 14, 10) xRadius:2 yRadius:2] fill];
	} else {
		[(kind == 3 ? [fg colorWithAlphaComponent:0.45] : fg) setStroke];
		[body stroke];
	}
	[fg setFill];
	NSRectFill(NSMakeRect(5, 13.5, 6, 1.5));
	switch (kind) {
	case 0: NSRectFill(NSMakeRect(7, 6, 2, 2)); break;
	case 1: [cInk() setFill]; NSRectFill(NSMakeRect(6, 5, 4, 4)); break;
	case 2: [cWarn() setFill]; NSRectFill(NSMakeRect(6, 5, 4, 4)); break;
	default: NSRectFill(NSMakeRect(5, 6.25, 6, 1.5)); break;
	}
}

// fg nil: take black or white from whatever the image is drawn on (the menu bar).
static NSImage *markImage(int kind, NSColor *fg) {
	NSImage *img = [NSImage imageWithSize:NSMakeSize(16, 16) flipped:YES drawingHandler:^BOOL(NSRect r) {
		NSColor *c = fg;
		if (!c) {
			NSAppearanceName n = [NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]];
			c = [n isEqualToString:NSAppearanceNameDarkAqua] ? NSColor.whiteColor : NSColor.blackColor;
		}
		drawMark(kind, c);
		return YES;
	}];
	// The plain states are one colour, so the menu bar may tint them itself.
	if (!fg && (kind == 0 || kind == 3)) img.template = YES;
	return img;
}

static NSImageView *markView(int kind, NSColor *fg) {
	NSImageView *v = [NSImageView imageViewWithImage:markImage(kind, fg)];
	v.frame = NSMakeRect(0, 0, 16, 16);
	return v;
}

// The Mac's screens, drawn the way they are arranged. Screens made for a
// viewer are orange; the one with the menu bar has a bar along its top.
@interface MapView : Box
@property(strong) NSArray<NSDictionary *> *displays;
@end

@implementation MapView
- (void)drawRect:(NSRect)dirty {
	[super drawRect:dirty];
	if (self.displays.count == 0) return;
	CGFloat minX = CGFLOAT_MAX, minY = CGFLOAT_MAX, maxX = -CGFLOAT_MAX, maxY = -CGFLOAT_MAX;
	for (NSDictionary *d in self.displays) {
		CGFloat x = [d[@"x"] doubleValue], y = [d[@"y"] doubleValue];
		minX = MIN(minX, x); minY = MIN(minY, y);
		maxX = MAX(maxX, x + [d[@"pw"] doubleValue]); maxY = MAX(maxY, y + [d[@"ph"] doubleValue]);
	}
	CGFloat s = MIN(MIN((self.bounds.size.width - 24) / (maxX - minX), (self.bounds.size.height - 20) / (maxY - minY)), 0.07);
	CGFloat left = (self.bounds.size.width - (maxX - minX) * s) / 2, top = (self.bounds.size.height - (maxY - minY) * s) / 2;
	for (NSDictionary *d in self.displays) {
		BOOL remote = [d[@"virtual"] boolValue];
		NSRect r = NSInsetRect(NSMakeRect(left + ([d[@"x"] doubleValue] - minX) * s, top + ([d[@"y"] doubleValue] - minY) * s, [d[@"pw"] doubleValue] * s, [d[@"ph"] doubleValue] * s), 3, 3);
		NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:2 yRadius:2];
		[(remote ? rgba(0xFF5C1A, 0.13) : cPanel()) setFill];
		[p fill];
		if (remote) { CGFloat dash[] = {3, 2}; [p setLineDash:dash count:2 phase:0]; }
		[(remote ? cAccent() : cRule()) setStroke];
		[p stroke];
		if ([d[@"main"] boolValue]) { [cFg() setFill]; NSRectFill(NSMakeRect(r.origin.x, r.origin.y, r.size.width, 3)); }
		NSString *name = remote ? [NSString stringWithFormat:@"%@ · %@×%@", d[@"name"], d[@"w"], d[@"h"]] : d[@"name"];
		NSAttributedString *label = capsString(name, 9, remote ? cAccent() : cMuted(), NO);
		if (label.size.width > r.size.width - 10) label = capsString(d[@"name"], 9, remote ? cAccent() : cMuted(), NO);
		if (label.size.width <= r.size.width - 10 && r.size.height > 24) [label drawAtPoint:NSMakePoint(r.origin.x + 5, NSMaxY(r) - 5 - label.size.height)];
	}
}
@end

// The frame around a screen while a device is connected: thin while it only
// watches, thick while it also controls.
@interface FrameView : NSView
@property(nonatomic) CGFloat thickness;
@end

@implementation FrameView
- (void)drawRect:(NSRect)dirty {
	if (self.thickness <= 0) return;
	NSBezierPath *p = [NSBezierPath bezierPathWithRect:NSInsetRect(self.bounds, self.thickness / 2, self.thickness / 2)];
	p.lineWidth = self.thickness;
	[cAccent() setStroke];
	[p stroke];
}
@end

@interface PanelWindow : NSPanel
@property(copy) void (^onKey)(NSString *key);
@end

@implementation PanelWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)performKeyEquivalent:(NSEvent *)e {
	if ((e.modifierFlags & NSEventModifierFlagCommand) && self.onKey) {
		NSString *k = e.charactersIgnoringModifiers;
		if ([k isEqualToString:@"q"] || [k isEqualToString:@","]) { self.onKey(k); return YES; }
	}
	return [super performKeyEquivalent:e];
}
- (void)cancelOperation:(id)sender { if (self.onKey) self.onKey(@"esc"); }
@end

// ---- the app ---------------------------------------------------------------

static NSMutableDictionary<NSNumber *, NSString *> *screenNames(void) {
	static NSMutableDictionary *d;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ d = [NSMutableDictionary new]; });
	return d;
}

void uiScreenName(uint32_t id, char *out, int max) {
	out[0] = 0;
	@autoreleasepool {
		@synchronized(screenNames()) {
			NSString *n = screenNames()[@(id)];
			if (n) strlcpy(out, n.UTF8String, max);
		}
	}
}

static BOOL loginEnabled(void) {
	if (@available(macOS 13.0, *)) return SMAppService.mainAppService.status == SMAppServiceStatusEnabled;
	return NO;
}

static void setLogin(BOOL on) {
	if (@available(macOS 13.0, *)) {
		NSError *err = nil;
		BOOL ok = on ? [SMAppService.mainAppService registerAndReturnError:&err] : [SMAppService.mainAppService unregisterAndReturnError:&err];
		if (!ok) NSLog(@"start at login: %@", err.localizedDescription);
	}
}

static void openSettings(NSString *pane) {
	[NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:pane]]];
}

@interface Sign : NSObject
@property(strong) NSWindow *frame;
@property(strong) NSPanel *tag;
@property(strong) NSString *shown;
@end
@implementation Sign
@end

@interface App : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(strong) NSStatusItem *item;
@property(strong) PanelWindow *panel;
@property(strong) NSWindow *setup;
@property(strong) NSDictionary *st;
@property(strong) NSString *panelKey, *setupKey;
@property(strong) NSTextField *kicker;
@property(strong) NSMutableArray<NSTextField *> *peerMeta;
@property(strong) NSMutableDictionary<NSNumber *, Sign *> *signs;
@property(strong) id outside, inside;
@property NSInteger forcedStep;
@property BOOL loginSeen, started;
@end

@implementation App

- (void)applicationDidFinishLaunching:(NSNotification *)n {
	// The two typefaces, from the app's Resources.
	NSString *fonts = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"fonts"];
	for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:fonts error:nil] ?: @[])
		CTFontManagerRegisterFontsForURL((__bridge CFURLRef)[NSURL fileURLWithPath:[fonts stringByAppendingPathComponent:f]], kCTFontManagerScopeProcess, NULL);

	self.signs = [NSMutableDictionary new];
	self.peerMeta = [NSMutableArray new];
	self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
	self.item.button.target = self;
	self.item.button.action = @selector(togglePanel);
	self.item.button.image = markImage(0, nil);

	// ⌃⌥⎋ ends every session from this Mac's keyboard.
	EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
	InstallApplicationEventHandler(&hotKeyPressed, 1, &spec, NULL, NULL);
	EventHotKeyRef ref;
	RegisterEventHotKey(kVK_Escape, controlKey | optionKey, (EventHotKeyID){'unaf', 1}, GetApplicationEventTarget(), 0, &ref);

	[NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(tick) userInfo:nil repeats:YES];
	[self tick];
}

static OSStatus hotKeyPressed(EventHandlerCallRef next, EventRef event, void *data) {
	act(@"end", @"");
	return noErr;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)a { return NO; }

- (void)soon {
	// Actions are carried out on the Go side; look again once they have landed.
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self tick]; });
}

- (NSArray<NSDictionary *> *)problems {
	NSMutableArray *p = [NSMutableArray new];
	if (![self.st[@"screen"] boolValue])
		[p addObject:@{ @"title" : @"Screen Recording is off", @"body" : @"Your devices get a test pattern instead of this Mac's screen.", @"fix" : @"Open Screen Recording settings", @"pane" : @"Privacy_ScreenCapture", @"hint" : @"Turn on “unafk-host”. This menu updates by itself." }];
	if (![self.st[@"control"] boolValue])
		[p addObject:@{ @"title" : @"Accessibility is off", @"body" : @"The picture reaches your devices, but their mouse and keyboard do nothing.", @"fix" : @"Open Accessibility settings", @"pane" : @"Privacy_Accessibility", @"hint" : @"Turn on “unafk-host”. This menu updates by itself." }];
	if (![self.st[@"tailscale"] boolValue])
		[p addObject:@{ @"title" : @"Tailscale is not connected", @"body" : @"Your devices cannot reach this Mac until it is.", @"fix" : @"Open Tailscale", @"pane" : @"", @"hint" : @"Connect Tailscale. This menu updates by itself." }];
	return p;
}

// 0 ready, 1 session, 2 attention, 3 paused.
- (int)kind {
	if ([self.st[@"peers"] count] > 0) return 1;
	if ([self problems].count > 0) return 2;
	if ([self.st[@"pausedMin"] integerValue] > 0) return 3;
	return 0;
}

- (void)tick {
	char *raw = goState();
	NSDictionary *st = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:raw length:strlen(raw)] options:0 error:nil];
	free(raw);
	if (![st isKindOfClass:NSDictionary.class]) return;
	self.st = st;
	gDark = [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] isEqualToString:NSAppearanceNameDarkAqua];
	@synchronized(screenNames()) {
		[screenNames() removeAllObjects];
		for (NSScreen *s in NSScreen.screens) screenNames()[s.deviceDescription[@"NSScreenNumber"]] = s.localizedName;
	}

	int kind = [self kind];
	self.item.button.image = markImage(kind, nil);
	self.item.button.toolTip = kind == 1 ? @"unafk host: a device is connected" : kind == 2 ? @"unafk host needs attention" : kind == 3 ? @"unafk host is paused" : @"unafk host is ready";
	[self updateSigns];
	if (self.panel.isVisible) [self showPanelContent];
	if (self.setup.isVisible) [self showSetupContent];
	if (!self.started) {
		self.started = YES;
		self.loginSeen = [st[@"setupDone"] boolValue];
		if (![st[@"setupDone"] boolValue]) [self openSetup];
	}
}

// ---- the panel under the menu bar icon ----

- (void)togglePanel {
	if (self.panel.isVisible) { [self closePanel]; return; }
	if (!self.panel) {
		PanelWindow *p = [[PanelWindow alloc] initWithContentRect:NSMakeRect(0, 0, 340, 100) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:YES];
		p.opaque = NO;
		p.backgroundColor = NSColor.clearColor;
		p.hasShadow = YES;
		p.level = NSPopUpMenuWindowLevel;
		p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
		__weak App *me = self;
		p.onKey = ^(NSString *k) {
			if ([k isEqualToString:@"q"]) [NSApp terminate:nil];
			else if ([k isEqualToString:@","]) { [me closePanel]; [me openSetup]; }
			else [me closePanel];
		};
		self.panel = p;
	}
	self.panelKey = nil;
	[self tick];
	[self showPanelContent];
	[self.panel makeKeyAndOrderFront:nil];
	__weak App *me = self;
	self.outside = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown handler:^(NSEvent *e) { [me closePanel]; }];
	self.inside = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown handler:^NSEvent *(NSEvent *e) {
		if (e.window != me.panel && e.window != me.item.button.window) [me closePanel];
		return e;
	}];
}

- (void)closePanel {
	[self.panel orderOut:nil];
	if (self.outside) [NSEvent removeMonitor:self.outside];
	if (self.inside) [NSEvent removeMonitor:self.inside];
	self.outside = self.inside = nil;
}

- (NSString *)kickerText {
	NSArray *peers = self.st[@"peers"];
	switch ([self kind]) {
	case 1: return [NSString stringWithFormat:@"Session · %@", clockText([peers.firstObject[@"secs"] integerValue])];
	case 2: return @"Needs attention";
	case 3: return [NSString stringWithFormat:@"Paused · %@ min left", self.st[@"pausedMin"]];
	default: return @"Ready";
	}
}

- (NSColor *)kickerColor {
	switch ([self kind]) {
	case 1: return cAccent();
	case 2: return gDark ? cWarn() : rgb(0xB07A00);
	case 3: return cMuted();
	default: return gDark ? cOk() : rgb(0x4E8A2A);
	}
}

- (NSString *)metaForPeer:(NSDictionary *)p {
	NSMutableArray *parts = [NSMutableArray arrayWithObject:[p[@"controlling"] boolValue] ? @"Controlling" : @"Viewing"];
	if ([p[@"sound"] boolValue]) [parts addObject:@"Sound"];
	[parts addObject:minutes([p[@"secs"] integerValue])];
	return [parts componentsJoinedByString:@" · "];
}

// Everything that changes what the panel is made of; the running clocks are not part of it.
- (NSString *)structureKey {
	NSMutableDictionary *s = [self.st mutableCopy];
	NSMutableArray *peers = [NSMutableArray new];
	for (NSDictionary *p in self.st[@"peers"]) [peers addObject:@[ p[@"name"], p[@"controlling"], p[@"sound"] ]];
	s[@"peers"] = peers;
	s[@"pausedMin"] = @([self.st[@"pausedMin"] integerValue] > 0);
	s[@"dark"] = @(gDark);
	s[@"login"] = @(loginEnabled());
	NSData *d = [NSJSONSerialization dataWithJSONObject:s options:NSJSONWritingSortedKeys error:nil];
	return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

- (void)showPanelContent {
	NSString *key = [self structureKey];
	if ([key isEqualToString:self.panelKey]) {
		// Only the clocks moved on.
		self.kicker.attributedStringValue = capsString([self kickerText], 10, [self kickerColor], NO);
		[self.kicker sizeToFit];
		NSArray *peers = self.st[@"peers"];
		for (NSUInteger i = 0; i < self.peerMeta.count && i < peers.count; i++) {
			self.peerMeta[i].attributedStringValue = capsString([self metaForPeer:peers[i]], 10, [peers[i][@"controlling"] boolValue] ? cAccent() : cMuted(), NO);
			[self.peerMeta[i] sizeToFit];
		}
		return;
	}
	self.panelKey = key;
	[self.peerMeta removeAllObjects];
	__weak App *me = self;
	NSDictionary *st = self.st;
	const CGFloat W = 340, P = 14, w = W - 2 * P;
	Box *root = box(cPanel(), cRule(), 6);
	__block CGFloat y = P;

	void (^divider)(void) = ^{
		Box *d = box(cRule(), nil, 0);
		d.frame = NSMakeRect(P, y + 12, w, 1);
		[root addSubview:d];
		y += 25;
	};
	void (^section)(NSString *) = ^(NSString *title) { y = place(root, caps(title, 10, cMuted(), NO), P, y, w) + 12; };
	void (^item)(NSString *, NSString *, NSColor *, void (^)(void)) = ^(NSString *title, NSString *keys, NSColor *color, void (^run)(void)) {
		Box *b = box(nil, nil, 2);
		b.lit = cPanel2();
		b.frame = NSMakeRect(P - 6, y, w + 12, 28);
		place(b, text(title, sans(13, 400), color), 6, 6, w - 40);
		if (keys) {
			NSTextField *k = text(keys, mono(11, NO), cMuted());
			place(b, k, w + 6 - widthOf(k), 7, 60);
		}
		b.onClick = run;
		[root addSubview:b];
		y += 28;
	};
	void (^toggle)(NSString *, NSString *, BOOL, NSString *) = ^(NSString *title, NSString *sub, BOOL on, NSString *action) {
		CGFloat top = y;
		CGFloat bottom = place(root, text(title, sans(13, 400), cFg()), P, y, w - 44);
		if (sub) bottom = place(root, caps(sub, 10, cMuted(), NO), P, bottom + 2, w - 44);
		Switch *s = [Switch new];
		s.on = on;
		s.frame = NSMakeRect(W - P - 34, top + (bottom - top - 18) / 2, 34, 18);
		s.onClick = ^{ act(action, on ? @"0" : @"1"); [me soon]; };
		[root addSubview:s];
		y = bottom + 12;
	};

	// Who and what this is.
	NSImageView *mark = markView([self kind], cFg());
	mark.frame = NSMakeRect(P, y, 16, 16);
	[root addSubview:mark];
	self.kicker = caps([self kickerText], 10, [self kickerColor], NO);
	place(root, self.kicker, P + 24, y + 2, w - 24);
	y += 20;
	y = place(root, text(st[@"name"], sans(22, 500), cFg()), P, y, w) + 4;
	NSString *where = [st[@"tailscale"] boolValue] ? [NSString stringWithFormat:@"Tailnet · %@", st[@"ip"]] : @"Tailnet · not connected";
	y = place(root, caps([NSString stringWithFormat:@"%@ · Host %@", where, st[@"version"]], 10, cMuted(), NO), P, y, w);
	divider();

	// What is wrong, and the one thing that fixes it.
	NSArray<NSDictionary *> *problems = [self problems];
	if (problems.count > 0) {
		NSDictionary *pr = problems.firstObject;
		Box *card = box(cPanel2(), nil, 2);
		CGFloat cw = w - 28, cy = 14;
		cy = place(card, caps([NSString stringWithFormat:@"01 of %lu %@", (unsigned long)problems.count, problems.count == 1 ? @"problem" : @"problems"], 10, cMuted(), NO), 14, cy, cw) + 10;
		cy = place(card, text(pr[@"title"], sans(18, 500), cFg()), 14, cy, cw) + 10;
		cy = place(card, text(pr[@"body"], sans(13, 400), cMuted()), 14, cy, cw) + 10;
		Box *fix = box(cAccent(), nil, 2);
		fix.frame = NSMakeRect(14, cy, cw, 36);
		NSTextField *label = text([pr[@"fix"] stringByAppendingString:@"  ↗"], sans(13, 600), cInk());
		CGFloat lw = widthOf(label);
		place(fix, label, (cw - lw) / 2, 10, lw + 4);
		NSString *pane = pr[@"pane"];
		fix.onClick = ^{
			if (pane.length == 0) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:@"/Applications/Tailscale.app"]];
			else {
				if ([pane isEqualToString:@"Privacy_ScreenCapture"]) CGRequestScreenCaptureAccess();
				openSettings(pane);
			}
			[me closePanel];
		};
		[card addSubview:fix];
		cy += 46;
		cy = place(card, caps(pr[@"hint"], 9, cMuted(), NO), 14, cy, cw) + 14;
		card.frame = NSMakeRect(P, y, w, cy);
		[root addSubview:card];
		y += cy + 12;

		NSArray *checks = @[
			@[ @"Screen Recording", st[@"screen"], @"On", @"Off" ], @[ @"Accessibility", st[@"control"], @"On", @"Off" ],
			@[ @"Tailscale", st[@"tailscale"], @"Connected", @"Not connected" ], @[ @"Start at login", @(loginEnabled()), @"On", @"Off" ],
		];
		for (NSArray *c in checks) {
			BOOL good = [c[1] boolValue];
			Box *led = box(good ? cOk() : ([c[0] isEqualToString:@"Start at login"] ? cMuted() : cErr()), nil, 0);
			led.frame = NSMakeRect(P, y + 4, 8, 8);
			[root addSubview:led];
			place(root, text(c[0], sans(13, 400), cFg()), P + 18, y, w - 120);
			NSTextField *state = caps(good ? c[2] : c[3], 10, cMuted(), NO);
			place(root, state, W - P - widthOf(state), y + 2, 140);
			y += 24;
		}
		y -= 8;
		divider();
	}

	// A newer version, and what happens with it.
	NSDictionary *up = st[@"update"];
	NSString *upVersion = up[@"version"], *upState = up[@"state"];
	if (upVersion.length > 0) {
		BOOL byHand = [upState isEqualToString:@"byhand"], installing = [upState isEqualToString:@"installing"], failed = [upState isEqualToString:@"failed"];
		NSString *sub = installing ? @"Installing. The host starts again by itself."
		    : byHand ? @"This copy cannot update itself"
		    : failed ? @"The install failed. The log says why."
		    : [up[@"auto"] boolValue] ? @"Installs when nobody is connected" : @"Not installed yet";
		Box *card = box(cPanel2(), nil, 2);
		card.frame = NSMakeRect(P, y, w, 50);
		place(card, text([NSString stringWithFormat:@"Version %@ is out", upVersion], sans(12, 500), cFg()), 10, 10, w - 100);
		place(card, text(sub, sans(11, 400), cMuted()), 10, 27, w - 96);
		if (!installing) {
			NSString *page = up[@"url"];
			Box *go = capsButton(byHand ? @"Get it" : @"Install", 10, cFg(), nil, cPanel(), ^{
				if (byHand) { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:page]]; [me closePanel]; }
				else { act(@"update", @""); [me soon]; }
			});
			[go setFrameOrigin:NSMakePoint(w - 10 - go.frame.size.width, 14)];
			[card addSubview:go];
		}
		[root addSubview:card];
		y += 50;
		divider();
	}

	// Who is connected, each with its own END.
	NSArray<NSDictionary *> *peers = st[@"peers"];
	section(@"01 — Connected");
	if (peers.count == 0) y = place(root, text(@"Nobody is connected.", sans(13, 400), cMuted()), P, y, w);
	for (NSDictionary *p in peers) {
		NSString *name = p[@"name"];
		Box *glyph = box(rgb(0x272727), rgb(0x3A3A38), 2);
		glyph.frame = NSMakeRect(P, y, 40, 40);
		BOOL headset = [name.lowercaseString containsString:@"quest"] || [name.lowercaseString containsString:@"headset"];
		NSImage *symbol = [NSImage imageWithSystemSymbolName:headset ? @"visionpro" : @"iphone" accessibilityDescription:nil] ?: [NSImage imageWithSystemSymbolName:@"display" accessibilityDescription:nil];
		if (symbol) {
			NSImageView *iv = [NSImageView imageViewWithImage:symbol];
			iv.contentTintColor = rgb(0xEDEDEA);
			iv.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:18 weight:NSFontWeightRegular];
			iv.frame = NSMakeRect(8, 8, 24, 24);
			[glyph addSubview:iv];
		}
		[root addSubview:glyph];
		place(root, text(name, sans(14, 500), cFg()), P + 50, y + 3, w - 100);
		NSTextField *meta = caps([self metaForPeer:p], 10, [p[@"controlling"] boolValue] ? cAccent() : cMuted(), NO);
		place(root, meta, P + 50, y + 23, w - 100);
		[self.peerMeta addObject:meta];
		Box *end = capsButton(@"End", 10, nil, cRule(), cFg(), ^{ act(@"end", name); [me soon]; });
		end.lit = cPanel2();
		[end setFrameOrigin:NSMakePoint(W - P - end.frame.size.width, y + 9)];
		[root addSubview:end];
		y += 52;
	}
	if (peers.count > 0) y -= 12;
	divider();

	// The screens, and anything the host changed about them.
	NSArray<NSDictionary *> *displays = st[@"displays"];
	section(@"02 — Displays");
	MapView *map = [MapView new];
	map.fill = cPanel2();
	map.radius = 2;
	map.displays = displays;
	map.frame = NSMakeRect(P, y, w, 84);
	[root addSubview:map];
	y += 84;
	for (NSDictionary *d in displays) {
		if (![d[@"virtual"] boolValue] || !([d[@"main"] boolValue] || [d[@"seen"] boolValue])) continue;
		BOOL seen = [d[@"seen"] boolValue];
		Box *card = box(rgba(0xFFC81F, 0.08), rgba(0xFFC81F, 0.33), 2);
		card.frame = NSMakeRect(P, y + 12, w, 50);
		place(card, text([NSString stringWithFormat:seen ? @"This Mac shows %@" : @"%@ is the main screen", d[@"name"]], sans(12, 500), cFg()), 10, 10, w - 100);
		place(card, text(seen ? @"Desktop and windows were moved to it" : @"Menu bar and Dock are out of sight here", sans(11, 400), cMuted()), 10, 27, w - 96);
		Box *restore = capsButton(@"Restore", 10, cFg(), nil, cPanel(), ^{ act(@"restore", @""); [me soon]; });
		[restore setFrameOrigin:NSMakePoint(w - 10 - restore.frame.size.width, 14)];
		[card addSubview:restore];
		[root addSubview:card];
		y += 62;
	}
	y += 12;
	for (NSDictionary *d in displays) {
		if (![d[@"virtual"] boolValue]) continue;
		NSString *id = [d[@"id"] stringValue];
		item([@"Remove " stringByAppendingString:d[@"name"]], nil, cFg(), ^{ act(@"remove", id); [me soon]; });
	}
	divider();

	NSInteger left = [st[@"pausedMin"] integerValue];
	toggle(@"Send sound", nil, [st[@"sound"] boolValue], @"sound");
	toggle(@"Keep awake", @"Display stays on while host runs", [st[@"awake"] boolValue], @"awake");
	toggle(@"Pause for 1 hour", left > 0 ? @"Refusing new connections" : @"Refuses new connections", left > 0, @"pause");
	toggle(@"Update by itself", @"When nobody is connected", [st[@"update"][@"auto"] boolValue], @"updates");
	y -= 12;
	divider();
	item(@"Settings…", @"⌘,", cFg(), ^{ [me closePanel]; [me openSetup]; });
	item(@"Quit Host", @"⌘Q", cFg(), ^{ [NSApp terminate:nil]; });
	y += P - 4;

	// Under the icon, kept on its screen.
	NSRect anchor = self.item.button.window.frame;
	NSRect screen = self.item.button.window.screen.visibleFrame;
	CGFloat x = MAX(NSMinX(screen) + 8, MIN(NSMidX(anchor) - W / 2, NSMaxX(screen) - W - 8));
	root.frame = NSMakeRect(0, 0, W, y);
	self.panel.contentView = root;
	[self.panel setFrame:NSMakeRect(x, NSMinY(anchor) - 6 - y, W, y) display:YES];
	[self.panel invalidateShadow];
}

// ---- first-run setup ----

- (void)openSetup {
	if (!self.setup) {
		NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 500) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO];
		w.titlebarAppearsTransparent = YES;
		w.titleVisibility = NSWindowTitleHidden;
		w.title = @"unafk host setup";
		w.releasedWhenClosed = NO;
		w.delegate = self;
		[w center];
		self.setup = w;
		// The one question macOS asks for us: may the host say when a session has ended.
		if (NSBundle.mainBundle.bundleIdentifier)
			[UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert completionHandler:^(BOOL ok, NSError *e) {}];
	}
	self.forcedStep = 0;
	self.setupKey = nil;
	[self showSetupContent];
	[NSApp activateIgnoringOtherApps:YES];
	[self.setup makeKeyAndOrderFront:nil];
}

- (void)showSetupContent {
	NSDictionary *st = self.st;
	BOOL screen = [st[@"screen"] boolValue], control = [st[@"control"] boolValue], login = loginEnabled();
	NSInteger step = self.forcedStep ?: (!screen ? 1 : !control ? 2 : !self.loginSeen ? 3 : 4);
	NSString *key = [NSString stringWithFormat:@"%ld|%d|%d|%d|%d|%@|%@|%@", (long)step, screen, control, login, gDark, st[@"name"], st[@"ip"], st[@"tailscale"]];
	if ([key isEqualToString:self.setupKey]) return;
	self.setupKey = key;
	__weak App *me = self;
	self.setup.backgroundColor = cPanel();
	self.setup.appearance = [NSAppearance appearanceNamed:gDark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
	Box *root = box(cPanel(), nil, 0);
	root.frame = NSMakeRect(0, 0, 760, 500);
	NSTextField *title = caps(@"unafk host · Setup", 10, cMuted(), NO);
	place(root, title, (760 - widthOf(title)) / 2, 12, 300);

	// The steps, down the side. A click goes to one.
	Box *rail = box(cPanel2(), nil, 0);
	rail.frame = NSMakeRect(0, 36, 220, 464);
	[root addSubview:rail];
	NSArray *names = @[ @"Screen Recording", @"Accessibility", @"Start at login", @"Ready" ];
	BOOL done[] = {screen, control, self.loginSeen && step != 3, NO};
	for (NSInteger i = 0; i < 4; i++) {
		BOOL current = step == i + 1;
		Box *row = box(current ? cPanel() : nil, nil, 2);
		row.lit = cPanel();
		row.frame = NSMakeRect(20, 24 + i * 48, 180, 44);
		BOOL ticked = done[i] && !current;
		Box *index = box(current ? cAccent() : ticked ? cFg() : nil, current || ticked ? nil : cRule(), 2);
		index.frame = NSMakeRect(10, 10, 24, 24);
		place(index, ticked ? text(@"✓", sans(13, 600), cPanel()) : caps([NSString stringWithFormat:@"%02ld", (long)i + 1], 10, current ? cInk() : cMuted(), NO), ticked ? 6 : 6, ticked ? 4 : 6, 20);
		[row addSubview:index];
		place(row, text(names[i], sans(13, current ? 600 : 400), current || ticked ? cFg() : cMuted()), 46, 14, 130);
		row.onClick = ^{ me.forcedStep = i + 1; [me showSetupContent]; };
		[rail addSubview:row];
	}
	place(rail, caps([NSString stringWithFormat:@"Host %@ · macOS", st[@"version"]], 9, cMuted(), NO), 20, 428, 180);

	// The step itself.
	const CGFloat X = 260, w = 460;
	__block CGFloat y = 68;
	y = place(root, caps([NSString stringWithFormat:@"Step %02ld / 04", (long)step], 10, step == 4 ? cMuted() : cAccent(), NO), X, y, w) + 18;
	void (^heading)(NSString *, NSString *) = ^(NSString *head, NSString *body) {
		y = place(root, text(head, sans(28, 500), cFg()), X, y, w) + 18;
		y = place(root, text(body, sans(14, 400), cMuted()), X, y, w) + 18;
	};
	// A row that looks like the one to switch on in System Settings.
	void (^preview)(NSString *, BOOL, void (^)(void)) = ^(NSString *label, BOOL on, void (^run)(void)) {
		Box *row = box(cPanel2(), cRule(), 2);
		row.frame = NSMakeRect(X, y, w, 52);
		Box *glyph = box(cInk(), nil, 6);
		glyph.frame = NSMakeRect(14, 12, 28, 28);
		NSImageView *mark = markView(0, rgb(0xEDEDEA));
		mark.frame = NSMakeRect(6, 6, 16, 16);
		[glyph addSubview:mark];
		[row addSubview:glyph];
		place(row, text(label, sans(13, 400), cFg()), 54, 18, 300);
		Switch *s = [Switch new];
		s.on = on;
		s.frame = NSMakeRect(w - 14 - 34, 17, 34, 18);
		s.onClick = run;
		[row addSubview:s];
		[root addSubview:row];
		y += 52 + 14;
	};
	void (^footer)(NSString *, NSColor *, NSString *, NSColor *, NSColor *, void (^)(void)) = ^(NSString *note, NSColor *led, NSString *button, NSColor *fill, NSColor *ink, void (^run)(void)) {
		CGFloat nx = X;
		if (led) {
			Box *l = box(led, nil, 0);
			l.frame = NSMakeRect(X, 445, 8, 8);
			[root addSubview:l];
			nx += 16;
		}
		place(root, caps(note, 10, cMuted(), NO), nx, 442, 330);
		Box *b = box(fill, nil, 2);
		NSTextField *label = text(button, sans(14, 600), ink);
		CGFloat lw = widthOf(label);
		b.frame = NSMakeRect(X + w - lw - 36, 428, lw + 36, 40);
		place(b, label, 18, 11, lw + 4);
		b.onClick = run;
		[root addSubview:b];
	};
	void (^next)(void) = ^{ me.forcedStep = 0; [me showSetupContent]; };

	if (step == 1) {
		heading(@"Let your devices see this screen", @"macOS calls this Screen Recording. Without it your devices get a test pattern instead of this Mac.");
		preview(@"unafk host", screen, nil);
		if (!screen) {
			y = place(root, text(@"macOS only lets the host see the screen after it has been reopened. If it does not offer to do that itself:", sans(12, 400), cMuted()), X, y, w) + 8;
			Box *again = capsButton(@"Reopen unafk host", 10, nil, cRule(), cFg(), ^{ [me relaunch]; });
			again.lit = cPanel2();
			[again setFrameOrigin:NSMakePoint(X, y)];
			[root addSubview:again];
			footer(@"Waiting for Screen Recording…", cWarn(), @"Open System Settings  ↗", cAccent(), cInk(), ^{ CGRequestScreenCaptureAccess(); openSettings(@"Privacy_ScreenCapture"); });
		} else footer(@"Screen Recording is on", cOk(), @"Continue", cFg(), cPanel(), next);
	} else if (step == 2) {
		heading(@"Let your devices use the mouse and keyboard", @"macOS calls this Accessibility. Without it you can see this Mac from your phone, but not work on it.");
		preview(@"unafk host", control, nil);
		if (!control) footer(@"Waiting for Accessibility…", cWarn(), @"Open System Settings  ↗", cAccent(), cInk(), ^{
			AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef) @{ (__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES });
			openSettings(@"Privacy_Accessibility");
		});
		else footer(@"Accessibility is on", cOk(), @"Continue", cFg(), cPanel(), next);
	} else if (step == 3) {
		heading(@"Start when you log in", @"Without it this Mac cannot be reached after a restart until you open unafk host yourself.");
		preview(@"Start unafk host at login", login, ^{ setLogin(!login); me.setupKey = nil; [me showSetupContent]; });
		footer(login ? @"Starts at login" : @"Does not start at login", login ? cOk() : cMuted(), @"Continue", cFg(), cPanel(), ^{ me.loginSeen = YES; next(); });
	} else {
		BOOL ready = screen && control && [st[@"tailscale"] boolValue];
		heading([NSString stringWithFormat:ready ? @"%@ is ready" : @"%@ is not ready yet", st[@"name"]],
		        ready ? @"Open unafk on your phone. This Mac is in the list." : @"Something below is still off. The menu bar icon says what, and how to fix it.");
		Box *card = box(cFg(), nil, 2);
		card.frame = NSMakeRect(X, y, w, 150);
		place(card, caps(ready ? @"Ready" : @"Not ready", 11, ready ? cOk() : cWarn(), NO), 20, 20, 200);
		Box *led = box(ready ? cOk() : cWarn(), nil, 0);
		led.frame = NSMakeRect(w - 30, 22, 10, 10);
		[card addSubview:led];
		NSArray *cells = @[
			@[ @"Screen", screen ? @"ON" : @"OFF" ], @[ @"Input", control ? @"ON" : @"OFF" ],
			@[ @"Tailnet", [st[@"tailscale"] boolValue] ? st[@"ip"] : @"OFF" ], @[ @"At login", login ? @"ON" : @"OFF" ],
		];
		for (NSUInteger i = 0; i < cells.count; i++) {
			CGFloat cx = 20 + i * 105;
			place(card, caps(cells[i][0], 9, rgb(0x8E8E8A), NO), cx, 94, 100);
			place(card, text(cells[i][1], mono(15, NO), cPanel()), cx, 110, 110);
		}
		[root addSubview:card];
		footer(@"The window closes. The host stays in the menu bar.", nil, @"Done", cFg(), cPanel(), ^{
			act(@"setupDone", @"");
			me.loginSeen = YES;
			[me.setup close];
		});
	}
	self.setup.contentView = root;
}

- (void)relaunch {
	NSTask *t = [NSTask new];
	t.launchPath = @"/bin/sh";
	t.arguments = @[ @"-c", @"sleep 1; open \"$0\"", NSBundle.mainBundle.bundlePath ];
	[t launch];
	[NSApp terminate:nil];
}

// ---- the sign on the screen while a device is connected ----

- (NSWindow *)signWindow:(BOOL)panel {
	NSWindow *w = panel ? [[NSPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO]
	                    : [[NSWindow alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
	w.title = kSignTitle;
	w.opaque = NO;
	w.backgroundColor = NSColor.clearColor;
	w.hasShadow = NO;
	w.level = NSStatusWindowLevel;
	w.releasedWhenClosed = NO;
	w.ignoresMouseEvents = YES;
	w.alphaValue = 0;
	// Kept out of what the viewer receives, on every Space, and never in the window list.
	w.sharingType = NSWindowSharingNone;
	w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
	return w;
}

// The frame and the tag exist on every real screen all the time and are only
// made visible during a session: the capture helper can then leave them out
// of the picture from its first frame.
- (void)updateSigns {
	NSArray<NSDictionary *> *peers = self.st[@"peers"];
	NSMutableSet *remote = [NSMutableSet new];
	// A virtual screen the Mac's own screens show is in front of someone at the Mac, so it gets the sign.
	for (NSDictionary *d in self.st[@"displays"]) if ([d[@"virtual"] boolValue] && ![d[@"seen"] boolValue]) [remote addObject:d[@"id"]];
	BOOL controlling = NO;
	for (NSDictionary *p in peers) controlling |= [p[@"controlling"] boolValue];
	NSString *who = peers.count == 0 ? @"" : peers.count == 1 ? peers.firstObject[@"name"] : [NSString stringWithFormat:@"%@ and %lu more", peers.firstObject[@"name"], (unsigned long)peers.count - 1];
	NSString *line = [NSString stringWithFormat:@"%@ %@ %@ this Mac", who, peers.count > 1 ? @"are" : @"is", controlling ? @"controlling" : @"viewing"];
	NSString *time = clockText([peers.firstObject[@"secs"] integerValue]);

	NSMutableSet *seen = [NSMutableSet new];
	for (NSScreen *screen in NSScreen.screens) {
		NSNumber *id = screen.deviceDescription[@"NSScreenNumber"];
		if (!id || [remote containsObject:id]) continue;
		[seen addObject:id];
		Sign *s = self.signs[id];
		if (!s) {
			s = [Sign new];
			s.frame = [self signWindow:NO];
			s.frame.contentView = [FrameView new];
			s.tag = (NSPanel *)[self signWindow:YES];
			[s.frame orderFrontRegardless];
			[s.tag orderFrontRegardless];
			self.signs[id] = s;
		}
		if (!NSEqualRects(s.frame.frame, screen.frame)) [s.frame setFrame:screen.frame display:YES];
		FrameView *fv = s.frame.contentView;
		CGFloat thickness = peers.count == 0 ? 0 : controlling ? 6 : 2;
		if (fv.thickness != thickness) { fv.thickness = thickness; fv.needsDisplay = YES; }
		s.frame.alphaValue = peers.count > 0 ? 1 : 0;
		s.tag.alphaValue = peers.count > 0 ? 1 : 0;
		s.tag.ignoresMouseEvents = peers.count == 0;
		if (peers.count == 0) { s.shown = nil; continue; }

		NSString *content = [NSString stringWithFormat:@"%@|%@", line, time];
		if (![content isEqualToString:s.shown]) {
			s.shown = content;
			Box *tag = box(cAccent(), nil, 2);
			Box *led = box(cInk(), nil, 0);
			led.frame = NSMakeRect(14, 14, 8, 8);
			[tag addSubview:led];
			NSTextField *label = caps(line, 11, cInk(), YES);
			CGFloat x = 34;
			place(tag, label, x, 11, 600);
			x += widthOf(label) + 12;
			NSTextField *clockLabel = text(time, mono(11, NO), rgba(0x161616, 0.6));
			place(tag, clockLabel, x, 11, 100);
			x += widthOf(clockLabel) + 12;
			Box *end = box(cInk(), nil, 2);
			end.frame = NSMakeRect(x, 4, 42, 28);
			place(end, caps(@"End", 10, rgb(0xEDEDEA), NO), 10, 8, 30);
			end.onClick = ^{ act(@"end", @""); };
			[tag addSubview:end];
			x += 42 + 4;
			tag.frame = NSMakeRect(0, 0, x, 36);
			s.tag.contentView = tag;
			// Below the menu bar, in the middle.
			[s.tag setFrame:NSMakeRect(NSMidX(screen.frame) - x / 2, NSMaxY(screen.visibleFrame) - 6 - 36, x, 36) display:YES];
		}
	}
	for (NSNumber *id in self.signs.allKeys) {
		if ([seen containsObject:id]) continue;
		[self.signs[id].frame close];
		[self.signs[id].tag close];
		[self.signs removeObjectForKey:id];
	}
}

@end

static App *gApp;

void uiRun(const char *bundleID) {
	@autoreleasepool {
		NSApplication *app = NSApplication.sharedApplication;
		[app setActivationPolicy:NSApplicationActivationPolicyAccessory];
		gApp = [App new];
		app.delegate = gApp;
		[app run];
	}
}

void uiNotify(const char *title, const char *body) {
	NSString *t = @(title), *b = @(body);
	dispatch_async(dispatch_get_main_queue(), ^{
		if (!NSBundle.mainBundle.bundleIdentifier) return;
		UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
		[center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s) {
			if (s.authorizationStatus != UNAuthorizationStatusAuthorized) return;
			UNMutableNotificationContent *c = [UNMutableNotificationContent new];
			c.title = t;
			c.body = b;
			[center addNotificationRequest:[UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString content:c trigger:nil] withCompletionHandler:nil];
		}];
	});
}
