// Display list, virtual displays and main-display selection.
//
// Virtual displays use CGVirtualDisplay, a CoreGraphics class Apple does not
// document (other screen tools rely on it too). A virtual display exists for
// as long as its object is alive, so they all disappear when the host quits.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import "displays_darwin.h"

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)w height:(NSUInteger)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(nonatomic) unsigned int hiDPI;
@property(nonatomic, copy) NSArray *modes;
@end
@interface CGVirtualDisplayDescriptor : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic) unsigned int maxPixelsWide, maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int productID, vendorID, serialNum;
@property(nonatomic, strong) dispatch_queue_t queue;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property(readonly) CGDirectDisplayID displayID;
@end

static NSMutableDictionary<NSNumber *, CGVirtualDisplay *> *virtuals(void) {
	static NSMutableDictionary *d;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ d = [NSMutableDictionary new]; });
	return d;
}

uint32_t qrMainDisplay(void) { return CGMainDisplayID(); }

int qrListDisplays(QRDisplay *out, int max) {
	CGDirectDisplayID ids[32];
	uint32_t n = 0;
	if (CGGetActiveDisplayList(32, ids, &n) != kCGErrorSuccess) return 0;
	int count = 0;
	@autoreleasepool { @synchronized(virtuals()) {
		for (uint32_t i = 0; i < n && count < max; i++) {
			if (CGDisplayMirrorsDisplay(ids[i]) != kCGNullDirectDisplay) continue;
			CGRect b = CGDisplayBounds(ids[i]);
			QRDisplay *d = &out[count++];
			d->id = ids[i];
			d->x = b.origin.x; d->y = b.origin.y; d->w = b.size.width; d->h = b.size.height;
			d->pw = (int)b.size.width; d->ph = (int)b.size.height;
			CGDisplayModeRef m = CGDisplayCopyDisplayMode(ids[i]);
			if (m) {
				d->pw = (int)CGDisplayModeGetPixelWidth(m);
				d->ph = (int)CGDisplayModeGetPixelHeight(m);
				CGDisplayModeRelease(m);
			}
			d->main = CGDisplayIsMain(ids[i]);
			d->virt = virtuals()[@(ids[i])] != nil;
			d->seen = 0;
			CGDirectDisplayID online[32];
			uint32_t on = 0;
			if (d->virt && CGGetOnlineDisplayList(32, online, &on) == kCGErrorSuccess)
				for (uint32_t j = 0; j < on; j++) d->seen |= CGDisplayMirrorsDisplay(online[j]) == ids[i];
		}
	} }
	return count;
}

// Each function below runs on a Go thread, which has no autorelease pool; without
// one a removed display's object would never be freed and the display would stay.
uint32_t qrAddVirtual(int w, int h) {
	@autoreleasepool {
	static unsigned int serial = 0;
	CGVirtualDisplayDescriptor *d = [CGVirtualDisplayDescriptor new];
	d.name = [NSString stringWithFormat:@"unafk screen %u", ++serial];
	d.maxPixelsWide = (unsigned int)w;
	d.maxPixelsHigh = (unsigned int)h;
	// Claims the size of a ~27" panel so macOS picks a normal UI scale.
	d.sizeInMillimeters = CGSizeMake(597, 597.0 * h / w);
	// macOS remembers settings per monitor identity and would give a new
	// screen the resolution of an earlier one with the same identity, so the
	// size is part of it.
	d.productID = 0x5100 + (serial & 0xff);
	d.vendorID = 0x5152;
	d.serialNum = (unsigned int)(w * 10000 + h);
	d.queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
	CGVirtualDisplay *v = [[CGVirtualDisplay alloc] initWithDescriptor:d];
	if (!v) return 0;
	CGVirtualDisplaySettings *s = [CGVirtualDisplaySettings new];
	s.hiDPI = 0;
	s.modes = @[ [[CGVirtualDisplayMode alloc] initWithWidth:w height:h refreshRate:60] ];
	if (![v applySettings:s] || v.displayID == 0) return 0;
	@synchronized(virtuals()) { virtuals()[@(v.displayID)] = v; }
	return v.displayID;
	}
}

// Mirroring is how the desktop moves: with every real screen showing the
// virtual one there is a single desktop, of the virtual screen's size, and
// macOS itself puts all windows on it. When the mirroring ends it puts them
// back. Moving windows one by one would miss full-screen and minimised ones.
int qrGather(uint32_t id) {
	CGDirectDisplayID ids[32];
	uint32_t n = 0;
	if (CGGetOnlineDisplayList(32, ids, &n) != kCGErrorSuccess) return 0;
	CGDisplayConfigRef cfg;
	if (CGBeginDisplayConfiguration(&cfg) != kCGErrorSuccess) return 0;
	int count = 0;
	@autoreleasepool { @synchronized(virtuals()) {
		if (!virtuals()[@(id)]) { CGCancelDisplayConfiguration(cfg); return 0; }
		for (uint32_t i = 0; i < n; i++) {
			if (ids[i] == id || virtuals()[@(ids[i])]) continue;
			if (CGConfigureDisplayMirrorOfDisplay(cfg, ids[i], id) == kCGErrorSuccess) count++;
		}
	} }
	if (count == 0) { CGCancelDisplayConfiguration(cfg); return 0; }
	return CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession) == kCGErrorSuccess;
}

int qrRelease(uint32_t id) {
	CGDirectDisplayID ids[32];
	uint32_t n = 0;
	if (CGGetOnlineDisplayList(32, ids, &n) != kCGErrorSuccess) return 0;
	CGDisplayConfigRef cfg;
	if (CGBeginDisplayConfiguration(&cfg) != kCGErrorSuccess) return 0;
	int count = 0;
	for (uint32_t i = 0; i < n; i++) {
		if (CGDisplayMirrorsDisplay(ids[i]) != id) continue;
		if (CGConfigureDisplayMirrorOfDisplay(cfg, ids[i], kCGNullDirectDisplay) == kCGErrorSuccess) count++;
	}
	if (count == 0) { CGCancelDisplayConfiguration(cfg); return 0; }
	return CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession) == kCGErrorSuccess;
}

int qrRemoveVirtual(uint32_t id) {
	qrRelease(id); // give the Mac's own screens their desktop back first
	@autoreleasepool {
		@synchronized(virtuals()) {
			if (!virtuals()[@(id)]) return 0;
			[virtuals() removeObjectForKey:@(id)];
		}
	}
	return 1;
}

// The main display is the one at the origin, so moving every display by the
// same offset makes the chosen one main and keeps the arrangement.
int qrSetMain(uint32_t id) {
	CGDirectDisplayID ids[32];
	uint32_t n = 0;
	if (CGGetActiveDisplayList(32, ids, &n) != kCGErrorSuccess) return 0;
	BOOL found = NO;
	for (uint32_t i = 0; i < n; i++) found |= ids[i] == id;
	if (!found) return 0;
	CGRect target = CGDisplayBounds(id);
	CGDisplayConfigRef cfg;
	if (CGBeginDisplayConfiguration(&cfg) != kCGErrorSuccess) return 0;
	for (uint32_t i = 0; i < n; i++) {
		CGRect b = CGDisplayBounds(ids[i]);
		CGConfigureDisplayOrigin(cfg, ids[i], (int32_t)(b.origin.x - target.origin.x), (int32_t)(b.origin.y - target.origin.y));
	}
	return CGCompleteDisplayConfiguration(cfg, kCGConfigureForSession) == kCGErrorSuccess;
}
