import Darwin
import Foundation

enum ChildProcessReaper {
    /// The caller hands off a child it spawned and still owns the wait for after
    /// signalling has finished. The unreaped child holds its PID until waitpid collects it.
    static func reapWhenExited(_ pid: pid_t) {
        guard pid > 0 else { return }
        // Darwin can take longer than the probe's deadline to finish an exit.
        // Use a dedicated thread so the wait occupies neither the probe nor a pooled worker.
        Thread.detachNewThread {
            while waitpid(pid, nil, 0) == -1, errno == EINTR {}
        }
    }
}
