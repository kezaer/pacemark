#import <CoreGraphics/CoreGraphics.h>
CGDirectDisplayID createQADisplay(bool *unavailable);
bool isQADisplay(CGDirectDisplayID display);
void destroyQADisplay(void);
pid_t qaResponsiblePID(void);
