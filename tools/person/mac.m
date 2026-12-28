// The Mac around Vein, as `person` pretends it. This library is loaded into the Vein that people get and takes the place of what macOS
// gives it: other programs, the network, the two sound devices with their permissions, the clipboard, loudspeakers and the screen.
// Below all that lies a sandbox, so what is forgotten here fails and does not reach the real Mac.
#import "person.h"
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreML/CoreML.h>
#import <QuartzCore/QuartzCore.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <crt_externs.h>
#include <objc/runtime.h>
#include <sandbox.h>
#include <spawn.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

/// macOS calls `mine` where any program of this process calls `theirs`. In here `theirs` stays what it is.
#define INSTEAD(mine, theirs) \
    __attribute__((used, section("__DATA,__interpose"))) static const void *const instead_of_##theirs[2] = {(void *)mine, (void *)theirs}

/// Whether Vein's own code called, and not one of macOS's frameworks.
#define VEIN called_by_vein(__builtin_return_address(0))
static BOOL called_by_vein(void *caller) {
    Dl_info info;
    return dladdr(caller, &info) && info.dli_fbase == _NSGetMachExecuteHeader();
}

NSString *given(NSString *name) { return NSProcessInfo.processInfo.environment[[@"PERSON_" stringByAppendingString:name]] ?: @""; }

/// What this Mac keeps from one start of Vein to the next.
static NSString *memory(void) { return [given(@"HOME") stringByAppendingPathComponent:@"mac.plist"]; }
static id kept(NSString *name) { return [NSDictionary dictionaryWithContentsOfFile:memory()][name]; }
static void keep(NSString *name, id value) {
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithContentsOfFile:memory()] ?: [NSMutableDictionary new];
    all[name] = value;
    [all writeToFile:memory() atomically:YES];
}

static NSMutableArray<NSString *> *notices;
void notice(NSString *what) { @synchronized(notices) { if (![notices containsObject:what]) [notices addObject:what]; } }
NSArray<NSString *> *noticed(void) { @synchronized(notices) { NSArray *all = notices.copy; [notices removeAllObjects]; return all; } }

IMP instead(Class of, SEL method, id body) {
    Method m = class_getInstanceMethod(of, method);
    IMP was = method_getImplementation(m);
    class_replaceMethod(of, method, imp_implementationWithBlock(body), method_getTypeEncoding(m));
    return was;
}

@implementation Question
@end
NSMutableArray<Question *> *questions;
static void ask(NSString *text, NSString *reason, NSString *no, NSString *yes, void (^answered)(BOOL)) {
    Question *q = [Question new];
    q.text = text, q.reason = reason, q.no = no, q.yes = yes, q.answered = answered;
    dispatch_async(dispatch_get_main_queue(), ^{ [questions addObject:q]; });
}

// Permissions. A program that runs keeps the answer that it knows, also when the person changes it in System Settings.

static NSString *const NAMES[] = {@"mac", @"microphone"};
static NSString *const LISTS[] = {@"Screen & System Audio Recording", @"Microphone"};
static NSString *const SERVICES[] = {@"kTCCServiceAudioCapture", @"kTCCServiceMicrophone"};
static NSString *const REASONS[] = {@"NSAudioCaptureUsageDescription", @"NSMicrophoneUsageDescription"};
static NSNumber *allowed[2];

static void ask_for(Device device, void (^answered)(BOOL)) {
    if (allowed[device]) return answered(allowed[device].boolValue);
    NSBundle *words = [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/TCC.framework"];
    NSString *text = [words localizedStringForKey:[@"REQUEST_ACCESS_SERVICE_" stringByAppendingString:SERVICES[device]] value:nil table:nil];
    ask([NSString stringWithFormat:text, @"Vein"], [NSBundle.mainBundle objectForInfoDictionaryKey:REASONS[device]], @"Don’t Allow", @"Allow", ^(BOOL yes) {
        allowed[device] = @(yes);
        keep(NAMES[device], @(yes));
        answered(yes);
    });
}

static int check_for_the_mac(CFStringRef service, CFDictionaryRef options) { return !allowed[TheMac] ? 2 : allowed[TheMac].boolValue ? 0 : 1; }
static void ask_for_the_mac(CFStringRef service, CFDictionaryRef options, void (^answered)(BOOL)) { ask_for(TheMac, answered); }
static void *find(void *library, const char *name) {
    if (VEIN && !strcmp(name, "TCCAccessPreflight")) return check_for_the_mac;
    if (VEIN && !strcmp(name, "TCCAccessRequest")) return ask_for_the_mac;
    return dlsym(library, name);
}
INSTEAD(find, dlsym);

static void show_settings(Device device) {
    ask([@"System Settings: Privacy & Security, " stringByAppendingString:LISTS[device]], @"Vein is turned off in this list.", @"Close", @"Turn On Vein", ^(BOOL yes) {
        if (!yes) return;
        keep(NAMES[device], @YES);
        ask(@"“Vein” may not be able to record until it is quit.", @"", @"Later", @"Quit & Reopen", ^(BOOL quit) {
            if (!quit) return;
            // person.py opens Vein again, unless it stays because it records.
            NSString *again = [given(@"HOME") stringByAppendingPathComponent:@"open"];
            [@"" writeToFile:again atomically:YES encoding:NSUTF8StringEncoding error:nil];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [NSFileManager.defaultManager removeItemAtPath:again error:nil]; });
            [NSApp terminate:nil];
        });
    });
}

// Other programs. What Vein asks about this Mac it hears from the real one, but the window says the name of the chip that was chosen:
// once there is a window, its thread asks for nothing else.

static NSArray<NSString *> *pretended(NSArray<NSString *> *words) {
    NSString *program = words[0], *last = words.lastObject;
    if ([program isEqual:@"/usr/bin/curl"]) return @[given(@"NETWORK_PROGRAM"), words[words.count - 2], last];
    if ([words containsObject:@"--after-update"]) {
        // person.py opens Vein again.
        [@"" writeToFile:[given(@"HOME") stringByAppendingPathComponent:@"open"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return @[@"/usr/bin/true"];
    }
    if ([program isEqual:@"/usr/bin/open"]) {
        if ([last hasSuffix:@"Privacy_Microphone"]) show_settings(Microphone);
        else if ([last hasSuffix:@"Privacy_ScreenCapture"]) show_settings(TheMac);
        else notice([NSString stringWithFormat:@"The Finder comes to the front and shows %@", last]);
        return @[@"/usr/bin/true"];
    }
    if ([last isEqual:@"machdep.cpu.brand_string"] && given(@"CHIP").length && NSThread.isMainThread && NSApp.windows.count) return @[@"/bin/echo", given(@"CHIP")];
    return words;
}
static int spawn(pid_t *pid, const char *program, const posix_spawn_file_actions_t *files, const posix_spawnattr_t *how, char *const words[], char *const environment[]) {
    if (!VEIN) return posix_spawnp(pid, program, files, how, words, environment);
    @autoreleasepool {
        NSMutableArray *asked = [NSMutableArray new];
        for (int i = 0; words[i]; i++) [asked addObject:@(words[i])];
        NSArray<NSString *> *now = pretended(asked);
        const char *list[now.count + 1];
        for (NSUInteger i = 0; i < now.count; i++) list[i] = now[i].UTF8String;
        list[now.count] = NULL;
        return posix_spawnp(pid, list[0], files, how, (char *const *)list, environment);
    }
}
INSTEAD(spawn, posix_spawnp);

// The download. What network.py sends are zeros, at the speed of the network. They make a file as long as it should be and take no room,
// and when a part is whole, the one of the installed Vein lies in its place.

static NSString *unfinished(void) { return [given(@"HOME") stringByAppendingString:@"/Library/Application Support/Vein/.unfinished/"]; }
static ssize_t put(int file, const void *bytes, size_t count) {
    char path[PATH_MAX];
    if (!VEIN || fcntl(file, F_GETPATH, path) || !strstr(path, "/Vein/.unfinished/")) return write(file, bytes, count);
    return ftruncate(file, lseek(file, 0, SEEK_END) + count) ? -1 : count;
}
INSTEAD(put, write);
static int move(const char *from, const char *to) {
    if (!VEIN || strncmp(from, unfinished().UTF8String, unfinished().length)) return rename(from, to);
    return symlink([given(@"MODEL") stringByAppendingPathComponent:@(from + unfinished().length)].fileSystemRepresentation, to);
}
INSTEAD(move, rename);

// A newer Vein, which comes out when `person release` says so. In here this class is all of Sparkle.

@interface SPUStandardUpdaterController : NSObject
@property id listener;
@property BOOL sessionInProgress;
@property (copy) NSString *displayVersionString;
@end
@interface NSObject (Listener)
- (void)updater:(id)u didFindValidUpdate:(id)update;
- (void)updaterDidNotFindUpdate:(id)u;
- (void)updater:(id)u willDownloadUpdate:(id)update withRequest:(id)request;
- (BOOL)updater:(id)u willInstallUpdateOnQuit:(id)update immediateInstallationBlock:(id)now;
- (BOOL)updater:(id)u shouldPostponeRelaunchForUpdate:(id)update untilInvokingBlock:(id)now;
@end
static NSString *ready;
@implementation SPUStandardUpdaterController
- (id)initWithStartingUpdater:(BOOL)starts updaterDelegate:(id)listener userDriverDelegate:(id)same {
    self.listener = listener;
    // It does not take a day here.
    [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) {
        if (self.newer && !self.sessionInProgress && [([NSUserDefaults.standardUserDefaults objectForKey:@"SUEnableAutomaticChecks"] ?: @YES) boolValue]) [self checkForUpdatesInBackground];
    }];
    return self;
}
- (id)updater { return self; }
- (id)userDriver { return self; }
- (void)dismissUpdateInstallation {}
- (BOOL)canCheckForUpdates { return !self.sessionInProgress; }
- (void)setAutomaticallyChecksForUpdates:(BOOL)on { [NSUserDefaults.standardUserDefaults setBool:on forKey:@"SUEnableAutomaticChecks"]; }
- (void)setAutomaticallyDownloadsUpdates:(BOOL)on {}
- (void)setHttpHeaders:(id)headers {}
- (NSString *)newer { return [NSString stringWithContentsOfFile:[given(@"HOME") stringByAppendingPathComponent:@"release"] encoding:NSUTF8StringEncoding error:nil]; }
- (void)look:(void (^)(void))found {
    self.sessionInProgress = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        self.displayVersionString = self.newer;
        if (self.newer) [self.listener updater:self didFindValidUpdate:self];
        else [self.listener updaterDidNotFindUpdate:self];
        if (self.newer && found) found();
        else self.sessionInProgress = NO;
    });
}
- (void)checkForUpdateInformation { [self look:nil]; }
- (void)checkForUpdatesInBackground {
    [self look:^{ [self.listener updater:self willDownloadUpdate:self withRequest:self]; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        ready = self.newer;
        [self.listener updater:self willInstallUpdateOnQuit:self immediateInstallationBlock:nil];
    }); }];
}
- (void)checkForUpdates:(id)sender {
    if (!self.newer) return ask(@"You’re up to date!", @"", @"Close", @"OK", ^(BOOL yes) {});
    ask(@"A new version of Vein is available!", [NSString stringWithFormat:@"Vein %@ is now available.", self.newer], @"Remind Me Later", @"Install Update", ^(BOOL yes) {
        if (yes) [self look:^{ ready = self.newer; [self.listener updater:self shouldPostponeRelaunchForUpdate:self untilInvokingBlock:nil]; }];
    });
}
@end
/// The newer one is in place as soon as Vein has ended.
static void end(int code) {
    if (ready) {
        NSURL *file = [NSBundle.mainBundle.bundleURL URLByAppendingPathComponent:@"Contents/Info.plist"];
        NSMutableDictionary *about = [[NSDictionary dictionaryWithContentsOfURL:file error:nil] mutableCopy];
        about[@"CFBundleShortVersionString"] = ready, about[@"CFBundleVersion"] = NSUUID.UUID.UUIDString;
        [about writeToURL:file error:nil];
        [NSFileManager.defaultManager removeItemAtPath:[given(@"HOME") stringByAppendingPathComponent:@"release"] error:nil];
    }
    _exit(code);
}
INSTEAD(end, _exit);

// The two sound devices, made of what is played and said. They run by the Mac's clock.

/// A microphone gets another number each time that it is connected, as from macOS. Each tap has a device behind it with the next number.
enum { SPEAKERS = 10, PLAYER = 40, MICROPHONES = 100, TAPS = 10000, FRAMES = 4096 };
static const double RATE = 48000;

@interface Sound : NSObject
@property AVAudioFile *file;
@property double starts;
@property float loud;
@property BOOL own;
@end
@implementation Sound
- (double)ends { return self.starts + self.file.length / self.file.processingFormat.sampleRate; }
/// Adds what of it falls into these frames from the time `at` on.
- (void)add:(float *)to at:(double)at {
    double rate = self.file.processingFormat.sampleRate, from = (at - self.starts) * rate;
    if (from < 0 || at >= self.ends) return;
    AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:self.file.processingFormat frameCapacity:FRAMES];
    self.file.framePosition = from;
    if (![self.file readIntoBuffer:b frameCount:FRAMES * rate / RATE error:nil]) return;
    for (int i = 0; i < FRAMES; i++) {
        AVAudioFrameCount j = i * rate / RATE;
        if (j < b.frameLength) to[i] += self.loud * b.floatChannelData[0][j];
    }
}
@end

static NSMutableArray<Sound *> *heard[2];
static dispatch_queue_t devices;

/// A device that somebody listens to.
@interface Running : NSObject {
@public
    AudioDeviceIOProc hear;
    void *who;
    dispatch_source_t clock;
    BOOL deaf;
}
@end
@implementation Running
@end
static NSMutableDictionary<NSNumber *, Running *> *running;

static void add_sound(Device device, NSURL *file, float loud, BOOL own) {
    double starts = NSDate.date.timeIntervalSince1970;
    Sound *s = [Sound new];
    s.file = [[AVAudioFile alloc] initForReading:file error:nil], s.starts = starts, s.loud = loud, s.own = own;
    dispatch_sync(devices, ^{
        // One video at a time, but Vein is heard beside it.
        [heard[device] filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(Sound *old, id _) { return old.own ? old.ends > starts : own; }]];
        [heard[device] addObject:s];
    });
}
void sounds(Device device, NSURL *file) { add_sound(device, file, 1, NO); }

static BOOL others_play(void) {
    __block BOOL any = NO;
    dispatch_sync(devices, ^{ for (Sound *s in heard[TheMac]) any |= !s.own && s.ends > NSDate.date.timeIntervalSince1970; });
    return any;
}

// The microphones that can be connected, and those that are, in the order in which they came.

typedef struct { NSString *name, *title; UInt32 transport; } Known;
static const Known KNOWN[] = {
    {@"own", @"MacBook Pro Microphone", kAudioDeviceTransportTypeBuiltIn}, {@"earbuds", @"QCY MeloBuds", kAudioDeviceTransportTypeBluetooth},
    {@"usb", @"USB Microphone", kAudioDeviceTransportTypeUSB}, {@"twin", @"USB Microphone", kAudioDeviceTransportTypeUSB},
    {@"iphone", @"iPhone Microphone", kAudioDeviceTransportTypeContinuityCaptureWireless}, {@"broken", @"Broken Microphone", kAudioDeviceTransportTypeUSB},
    {@"dead", @"Dead Microphone", kAudioDeviceTransportTypeUSB},
};
enum { KINDS = sizeof KNOWN / sizeof *KNOWN };
static NSMutableArray<NSNumber *> *connected;
static BOOL shut;
static struct { AudioObjectPropertyListenerProc tell; void *who; } listener;

static BOOL is_microphone(AudioObjectID id) { return id >= MICROPHONES && id < TAPS; }
static Known known(AudioObjectID id) { return KNOWN[id % KINDS]; }
static BOOL is_there(AudioObjectID id) {
    __block BOOL there = !is_microphone(id);
    dispatch_sync(devices, ^{ there |= [connected containsObject:@(id)]; });
    return there;
}
BOOL plug(NSString *name, BOOL in) {
    static UInt32 times = MICROPHONES / KINDS + 1;
    for (int i = 0; i < KINDS; i++) if ([KNOWN[i].name isEqual:name]) {
        dispatch_sync(devices, ^{
            [connected filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSNumber *one, id _) { return one.intValue % KINDS != i; }]];
            if (in) [connected addObject:@(times++ * KINDS + i)];
        });
        AudioObjectPropertyAddress what = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, 0};
        if (listener.tell) listener.tell(kAudioObjectSystemObject, 1, &what, listener.who);
        return YES;
    }
    return NO;
}
static OSStatus listen_for(AudioObjectID id, const AudioObjectPropertyAddress *what, AudioObjectPropertyListenerProc tell, void *who) {
    if (!VEIN) return AudioObjectAddPropertyListener(id, what, tell, who);
    listener.tell = tell, listener.who = who;
    return 0;
}
INSTEAD(listen_for, AudioObjectAddPropertyListener);
void lid(BOOL now) {
    shut = now;
    dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidChangeScreenParametersNotification object:NSApp]; });
}
static CFTypeRef ask_hardware(io_registry_entry_t of, CFStringRef what, CFAllocatorRef by, IOOptionBits how) {
    return VEIN ? CFRetain(shut ? kCFBooleanTrue : kCFBooleanFalse) : IORegistryEntryCreateCFProperty(of, what, by, how);
}
INSTEAD(ask_hardware, IORegistryEntryCreateCFProperty);
void deafen(void) { dispatch_sync(devices, ^{ for (NSNumber *id in running) running[id]->deaf |= id.intValue >= TAPS; }); }

static OSStatus start(AudioObjectID id, AudioDeviceIOProcID hear) {
    if (!VEIN) return AudioDeviceStart(id, hear);
    Device d = is_microphone(id) ? Microphone : TheMac;
    NSString *name = d == Microphone ? known(id).name : nil;
    usleep(200000);
    if (!is_there(id) || [name isEqual:@"broken"]) return kAudioHardwareUnspecifiedError;
    __block UInt64 count = 0;
    UInt64 began = AudioGetCurrentHostTime();
    double date = NSDate.date.timeIntervalSince1970;
    __block Running *r;
    dispatch_sync(devices, ^{ r = running[@(id)]; });
    r->clock = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, devices);
    dispatch_source_set_timer(r->clock, DISPATCH_TIME_NOW, FRAMES / RATE * NSEC_PER_SEC, 0);
    dispatch_source_set_event_handler(r->clock, ^{
        if ((d == Microphone && ![connected containsObject:@(id)]) || [name isEqual:@"dead"]) return;
        while (AudioConvertHostTimeToNanos(AudioGetCurrentHostTime() - began) >= (count + FRAMES) / RATE * 1e9) {
            float sound[FRAMES];
            // No room is silent, but a Mac that plays nothing is. Earbuds bring nothing but silence until they have changed over, and the
            // Mac's own microphone does while the lid is shut.
            BOOL silent = ([name isEqual:@"earbuds"] && count < RATE * 0.75) || ([name isEqual:@"own"] && shut) || r->deaf;
            for (int i = 0; i < FRAMES; i++) sound[i] = d == Microphone && !silent ? (arc4random() / (float)UINT32_MAX - 0.5f) * 0.001f : 0;
            if (!silent) for (Sound *s in heard[d]) [s add:sound at:date + count / RATE];
            AudioBufferList list = {1, {{1, sizeof sound, sound}}};
            AudioTimeStamp at = {.mSampleTime = count, .mHostTime = began + AudioConvertNanosToHostTime(count / RATE * 1e9)};
            r->hear(id, &at, &list, &at, &list, &at, r->who);
            count += FRAMES;
        }
    });
    dispatch_resume(r->clock);
    return 0;
}
INSTEAD(start, AudioDeviceStart);
static OSStatus stop(AudioObjectID id, AudioDeviceIOProcID hear) {
    if (!VEIN) return AudioDeviceStop(id, hear);
    // After this no block comes any more.
    dispatch_sync(devices, ^{ if (running[@(id)]->clock) dispatch_source_cancel(running[@(id)]->clock); });
    return 0;
}
INSTEAD(stop, AudioDeviceStop);
static OSStatus attach(AudioObjectID id, AudioDeviceIOProc hear, void *who, AudioDeviceIOProcID *made) {
    if (!VEIN) return AudioDeviceCreateIOProcID(id, hear, who, made);
    Running *r = [Running new];
    r->hear = *made = hear, r->who = who;
    dispatch_sync(devices, ^{ running[@(id)] = r; });
    return 0;
}
INSTEAD(attach, AudioDeviceCreateIOProcID);
static OSStatus detach(AudioObjectID id, AudioDeviceIOProcID hear) {
    if (!VEIN) return AudioDeviceDestroyIOProcID(id, hear);
    dispatch_sync(devices, ^{ [running removeObjectForKey:@(id)]; });
    return 0;
}
INSTEAD(detach, AudioDeviceDestroyIOProcID);
static OSStatus tap(CATapDescription *of, AudioObjectID *made) {
    static _Atomic UInt32 taps = 0;
    return VEIN ? (*made = TAPS + 2 * taps++, 0) : AudioHardwareCreateProcessTap(of, made);
}
INSTEAD(tap, AudioHardwareCreateProcessTap);
static OSStatus untap(AudioObjectID id) { return VEIN ? 0 : AudioHardwareDestroyProcessTap(id); }
INSTEAD(untap, AudioHardwareDestroyProcessTap);
static OSStatus join(CFDictionaryRef of, AudioObjectID *made) {
    static _Atomic UInt32 taps = 0;
    return VEIN ? (*made = TAPS + 2 * taps++ + 1, 0) : AudioHardwareCreateAggregateDevice(of, made);
}
INSTEAD(join, AudioHardwareCreateAggregateDevice);
static OSStatus part(AudioObjectID id) { return VEIN ? 0 : AudioHardwareDestroyAggregateDevice(id); }
INSTEAD(part, AudioHardwareDestroyAggregateDevice);
static OSStatus set(AudioObjectID id, const AudioObjectPropertyAddress *what, UInt32 m, const void *q, UInt32 bytes, const void *to) {
    return VEIN ? 0 : AudioObjectSetPropertyData(id, what, m, q, bytes, to);
}
INSTEAD(set, AudioObjectSetPropertyData);
static OSStatus get(AudioObjectID id, const AudioObjectPropertyAddress *what, UInt32 m, const void *q, UInt32 *bytes, void *to) {
    if (!VEIN) return AudioObjectGetPropertyData(id, what, m, q, bytes, to);
    if (!is_there(id)) return kAudioHardwareBadObjectError;
    BOOL hears = is_microphone(id);
    __block NSArray<NSNumber *> *all;
    dispatch_sync(devices, ^{ all = connected.copy; });
    switch (what->mSelector) {
        case kAudioHardwarePropertyDefaultOutputDevice: *(UInt32 *)to = SPEAKERS; return 0;
        case kAudioHardwarePropertyDefaultInputDevice: *(UInt32 *)to = all.lastObject.unsignedIntValue; return 0;
        case kAudioHardwarePropertyDevices:
            *(UInt32 *)to = SPEAKERS;
            for (NSUInteger i = 0; i < all.count; i++) ((UInt32 *)to)[i + 1] = all[i].unsignedIntValue;
            *bytes = 4 * (UInt32)(all.count + 1);
            return 0;
        case kAudioDevicePropertyDeviceUID: *(CFStringRef *)to = CFBridgingRetain(hears ? known(id).name : @"speakers"); return 0;
        case kAudioObjectPropertyName: *(CFStringRef *)to = CFBridgingRetain(hears ? known(id).title : @"MacBook Pro Speakers"); return 0;
        case kAudioDevicePropertyTransportType: *(UInt32 *)to = hears ? known(id).transport : kAudioDeviceTransportTypeBuiltIn; return 0;
        case kAudioDevicePropertyDataSource: *(UInt32 *)to = 'imic'; return 0;
        case kAudioDevicePropertyDeviceCanBeDefaultDevice: *(UInt32 *)to = hears; return 0;
        case kAudioDevicePropertyStreamFormat: *(AudioStreamBasicDescription *)to = (AudioStreamBasicDescription){.mSampleRate = RATE, .mChannelsPerFrame = 1}; return 0;
        case kAudioHardwarePropertyProcessObjectList: *(UInt32 *)to = PLAYER, *bytes = 4; return 0;
        case kAudioProcessPropertyIsRunningOutput: *(UInt32 *)to = others_play(); return 0;
        case kAudioDevicePropertyBufferFrameSize: *(UInt32 *)to = FRAMES; return 0;
        case kAudioTapPropertyUID: *(CFStringRef *)to = CFStringCreateCopy(NULL, CFSTR("person")); return 0;
        default: return kAudioHardwareUnknownPropertyError;
    }
}
INSTEAD(get, AudioObjectGetPropertyData);

// What Vein itself lets one hear stays silent here, but its Mac hears it and the person is told.

static void silence_vein(void) {
    instead(NSSound.class, @selector(play), ^BOOL(NSSound *s) {
        if (s.volume == 0) return YES;
        NSURL *file = [NSBundle.mainBundle URLForResource:s.name withExtension:@"wav"];
        if (file) add_sound(TheMac, file, s.volume, YES);
        notice(@"You hear a short sound from Vein");
        return YES;
    });
    __block IMP was = instead(AVPlayer.class, @selector(setRate:), ^(AVPlayer *p, float rate) {
        // Volume 0 would still open the real loudspeakers.
        for (AVPlayerItemTrack *t in p.currentItem.tracks) if ([t.assetTrack.mediaType isEqual:AVMediaTypeAudio]) t.enabled = NO;
        if (rate > 0 && !p.muted) notice(@"You hear the recording");
        ((void (*)(id, SEL, float))was)(p, @selector(setRate:), rate);
    });
    instead(NSFileManager.class, @selector(trashItemAtURL:resultingItemURL:error:), ^BOOL(NSFileManager *files, NSURL *file, NSURL **there, NSError **why) {
        NSURL *to = [NSURL fileURLWithPath:[given(@"HOME") stringByAppendingFormat:@"/.Trash/%@", file.lastPathComponent]];
        if ([files fileExistsAtPath:to.path]) to = [to.URLByDeletingLastPathComponent URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingFormat:@" %@", file.lastPathComponent]];
        if (there) *there = to;
        return [files moveItemAtURL:file toURL:to error:why];
    });
    instead(NSResponder.class, @selector(noResponderFor:), ^(id r, SEL event) { if (event == @selector(keyDown:)) notice(@"You hear the Mac's alert sound: nothing here takes that key"); });
}
static void no_alert(SystemSoundID id) {}
INSTEAD(no_alert, AudioServicesPlayAlertSound);
static void no_sound(SystemSoundID id) {}
INSTEAD(no_sound, AudioServicesPlaySystemSound);

// The screen. Vein's windows lie below the picture of the desktop, where nobody sees them, and Vein believes that they are in front.

NSSavePanel *panel;
NSArray<NSURL *> *chosen;

/// In the order in which they came to the front. AppKit's own list leaves panels out.
static NSMutableArray<NSWindow *> *ordered;
NSArray<NSWindow *> *in_sight(void) {
    return [ordered filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSWindow *w, id _) { return w.visible && w.alphaValue > 0; }]];
}
NSWindow *front(void) {
    for (NSWindow *w in in_sight()) if (w.canBecomeKeyWindow) return w;
    return nil;
}

@interface NSObject (Keys)
- (BOOL)interpretEventAsCommand:(NSEvent *)e forClient:(id)client;
@end

static void hide_vein(void) {
    ordered = [NSMutableArray new];
    instead(NSApplication.class, @selector(setActivationPolicy:), ^BOOL(id a, NSInteger policy) { return YES; });
    for (NSString *name in @[@"activateIgnoringOtherApps:", @"activate"]) instead(NSApplication.class, NSSelectorFromString(name), ^(id a) {});
    __block IMP order = instead(NSWindow.class, @selector(orderWindow:relativeTo:), ^(NSWindow *w, NSWindowOrderingMode how, NSInteger other) {
        NSWindow *before = front();
        // Below the picture of the desktop, which lies at kCGDesktopWindowLevelKey - 1. In one level the window that came last would cover it.
        w.level = CGWindowLevelForKey(kCGMinimumWindowLevelKey) + 1;
        ((void (*)(id, SEL, NSInteger, NSInteger))order)(w, @selector(orderWindow:relativeTo:), how, 0);
        [ordered removeObject:w];
        if (how != NSWindowOut) [ordered insertObject:w atIndex:how == NSWindowAbove ? 0 : ordered.count];
        if (front() == before) return;
        if (before) [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidResignKeyNotification object:before];
        if (front()) [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeKeyNotification object:front()];
    });
    for (NSString *name in @[@"isActive", @"_isActive"]) if ([NSApplication instancesRespondToSelector:NSSelectorFromString(name)]) instead(NSApplication.class, NSSelectorFromString(name), ^BOOL(id a) { return YES; });
    for (NSString *name in @[@"keyWindow", @"mainWindow"]) instead(NSApplication.class, NSSelectorFromString(name), ^NSWindow *(id a) { return front(); });
    for (NSString *name in @[@"isKeyWindow", @"isMainWindow"]) instead(NSWindow.class, NSSelectorFromString(name), ^BOOL(id w) { return w == front(); });
    for (NSString *c in @[@"NSWindow", @"NSThemeFrame", @"NSFrameView"]) {
        for (NSString *name in @[@"_hasActiveControls", @"_hasActiveAppearance", @"_hasActiveAppearanceIgnoringKeyFocus", @"_hasKeyAppearance", @"hasKeyAppearance", @"_hasMainAppearance", @"hasMainAppearance"]) {
            if ([NSClassFromString(c) instancesRespondToSelector:NSSelectorFromString(name)]) instead(NSClassFromString(c), NSSelectorFromString(name), ^BOOL(id w) { return YES; });
        }
    }
    instead(NSWindow.class, @selector(occlusionState), ^NSUInteger(NSWindow *w) { return w.visible ? NSWindowOcclusionStateVisible : 0; });
    // A covered window gets no frames.
    instead(NSView.class, @selector(displayLinkWithTarget:selector:), ^(id v, id target, SEL call) { return [NSScreen.mainScreen displayLinkWithTarget:target selector:call]; });
    for (NSString *name in @[@"toggleFullScreen:", @"miniaturize:"]) instead(NSWindow.class, NSSelectorFromString(name), ^(id w, id sender) { notice(@"This pretended Mac has no full screen and no Dock, so nothing happens"); });
    instead(object_getClass(NSCursor.class), @selector(setHiddenUntilMouseMoves:), ^(id c, BOOL on) {});
    // A program without a Dock icon may not hide.
    __block IMP valid = instead(NSApplication.class, @selector(validateMenuItem:), ^BOOL(id a, NSMenuItem *i) { return i.action == @selector(hide:) || ((BOOL (*)(id, SEL, id))valid)(a, @selector(validateMenuItem:), i); });
    instead(NSApplication.class, @selector(hide:), ^(NSApplication *a, id sender) { for (NSWindow *w in a.windows) [w orderOut:nil]; });
    // All programs share the pasteboards with a name, not only that for copying. person.py clears these when the Mac ends.
    __block IMP named = instead(object_getClass(NSPasteboard.class), @selector(pasteboardWithName:), ^(id c, NSString *name) { return ((id (*)(id, SEL, id))named)(c, @selector(pasteboardWithName:), [NSString stringWithFormat:@"%@ %@", [given(@"HOME") lastPathComponent], name]); });
    instead(object_getClass(NSPasteboard.class), @selector(generalPasteboard), ^(id c) { return [NSPasteboard pasteboardWithName:NSPasteboardNameGeneral]; });
    // Keys mean what they always do in text, but no input method of the real keyboard gets them first.
    instead(NSTextView.class, @selector(keyDown:), ^(NSTextView *t, NSEvent *e) {
        if ([[NSClassFromString(@"NSKeyBindingManager") performSelector:@selector(sharedKeyBindingManager)] interpretEventAsCommand:e forClient:t]) return;
        if (t.editable && !(e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) [t insertText:e.characters replacementRange:NSMakeRange(NSNotFound, 0)];
    });
    instead(NSSavePanel.class, @selector(runModal), ^NSModalResponse(NSSavePanel *p) {
        for (panel = p, chosen = nil; !chosen;) [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        panel = nil;
        return chosen.count ? NSModalResponseOK : NSModalResponseCancel;
    });
    instead(NSOpenPanel.class, @selector(URLs), ^(id p) { return chosen; });
    instead(NSSavePanel.class, @selector(URL), ^(id p) { return chosen.firstObject; });
    instead(NSAlert.class, @selector(runModal), ^NSModalResponse(NSAlert *a) {
        __block NSModalResponse answer = 0;
        BOOL asks = a.buttons.count > 1;
        Question *q = [Question new];
        q.text = a.messageText, q.reason = a.informativeText, q.no = asks ? a.buttons[1].title : @"OK", q.yes = asks ? a.buttons[0].title : @"", q.alert = a;
        q.answered = ^(BOOL yes) { answer = yes || !asks ? NSAlertFirstButtonReturn : NSAlertSecondButtonReturn; };
        [questions addObject:q];
        while (!answer) [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        return answer;
    });
}

/// Of each part of the encoder that a Mac opens first macOS makes programs for its Neural Engine. The installed Vein has them already.
static void compile_slowly(void) {
    __block IMP was = instead(object_getClass(MLModel.class), @selector(modelWithContentsOfURL:configuration:error:), ^(id c, NSURL *url, id how, NSError **why) {
        NSString *part = [@"compiled " stringByAppendingString:url.path.lastPathComponent];
        if (!kept(part)) usleep(given(@"COMPILE_SECONDS").doubleValue * 1e6);
        keep(part, @YES);
        return ((id(*)(id, SEL, id, id, NSError **))was)(c, @selector(modelWithContentsOfURL:configuration:error:), url, how, why);
    });
}

void pretend(void) {
    notices = [NSMutableArray new], questions = [NSMutableArray new];
    devices = dispatch_queue_create("devices", DISPATCH_QUEUE_SERIAL);
    running = [NSMutableDictionary new], connected = [NSMutableArray new];
    for (NSString *name in [given(@"MICROPHONES") componentsSeparatedByString:@","]) plug(name, YES);
    for (int d = 0; d < 2; d++) allowed[d] = kept(NAMES[d]), heard[d] = [NSMutableArray new];
    instead(object_getClass(AVCaptureDevice.class), @selector(authorizationStatusForMediaType:), ^AVAuthorizationStatus(id c, id kind) {
        return !allowed[Microphone] ? AVAuthorizationStatusNotDetermined : allowed[Microphone].boolValue ? AVAuthorizationStatusAuthorized : AVAuthorizationStatusDenied;
    });
    instead(object_getClass(AVCaptureDevice.class), @selector(requestAccessForMediaType:completionHandler:), ^(id c, id kind, void (^answered)(BOOL)) { ask_for(Microphone, answered); });
    silence_vein();
    hide_vein();
    compile_slowly();
    // Whoever asks for a permission or for sound asks one of the services named here, so no question and no sound can come from this.
    NSString *rules = [NSString stringWithFormat:@"(version 1)(allow default)"
        "(deny network* (remote ip))"
        "(deny file-write* (subpath \"%@\"))(allow file-write* (subpath \"%@\") (subpath \"%@\"))"
        "(deny lsopen appleevent-send device-microphone)"
        "(deny process-exec (literal \"/usr/bin/open\"))"
        "(deny mach-lookup (global-name \"com.apple.tccd\") (global-name \"com.apple.tccd.system\")"
        " (global-name \"com.apple.audio.coreaudiod\") (global-name \"com.apple.audio.audiohald\") (global-name \"com.apple.audio.SystemSoundServer-OSX\"))",
        given(@"REAL_HOME"), given(@"REAL_CACHES"), given(@"PICTURES")];
    char *why = NULL;
    if (sandbox_init(rules.UTF8String, 0, &why)) { fprintf(stderr, "no sandbox: %s\n", why); _exit(1); }
}
