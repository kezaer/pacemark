#import <CoreGraphics/CoreGraphics.h>
CGDirectDisplayID createQADisplay(void);
bool isQADisplay(CGDirectDisplayID display);
void destroyQADisplay(void);
pid_t qaResponsiblePID(void);
