#import <CoreGraphics/CoreGraphics.h>
CGDirectDisplayID createQADisplay(bool hiDPI, bool *unavailable);
bool isQADisplay(CGDirectDisplayID display);
void destroyQADisplay(void);
pid_t qaResponsiblePID(void);
