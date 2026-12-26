// Between the Mac that `person` pretends (mac.m) and the person in front of it (eyes.m).
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>

/// A setting that person.py gave this Mac, "" where it gave none.
NSString *given(NSString *name);

/// Something that the person notices and no picture shows: a sound, or another app that opens.
void notice(NSString *what);
NSArray<NSString *> *noticed(void);

/// What macOS asks over everything else, until the person answers with the first or the second button.
@interface Question : NSObject
@property NSString *text, *reason, *no, *yes;
@property(copy) void (^answered)(BOOL yes);
@end
extern NSMutableArray<Question *> *questions;

/// The panel in which the person is to choose files. One that has some is done, and one that has none was cancelled.
extern NSOpenPanel *panel;
extern NSArray<NSURL *> *chosen;

typedef NS_ENUM(NSInteger, Device) { TheMac, Microphone };
/// From now on the Mac plays this file or the microphone hears it.
void sounds(Device device, NSURL *file);
/// Connects a microphone to this Mac, or takes it away. False where this Mac knows none of that name.
BOOL plug(NSString *name, BOOL in);
void lid(BOOL shut);
/// macOS hands out nothing but silence from now on to whoever hears what the Mac plays, until they begin anew.
void deafen(void);

/// Gives a method another body and returns the one it had.
IMP instead(Class of, SEL method, id body);

/// The windows of Vein that are open, the front one first.
NSArray<NSWindow *> *in_sight(void);
/// The one that the person uses.
NSWindow *front(void);

void pretend(void);
