import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#else
#error("WQHDLockProbe requires Darwin or Glibc POSIX APIs.")
#endif

private enum ProbeExitCode: Int32 {
    case acquired = 0
    case busy = 10
    case invalidArguments = 20
    case openFailed = 21
    case lockFailed = 22
}

private func finish(_ code: ProbeExitCode) -> Never {
    exit(code.rawValue)
}

guard CommandLine.arguments.count == 2 else {
    finish(.invalidArguments)
}

let lockPath = CommandLine.arguments[1]
guard !lockPath.isEmpty, lockPath.utf8.count <= 4096 else {
    finish(.invalidArguments)
}

let descriptor = lockPath.withCString { path in
    open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
}
guard descriptor >= 0 else {
    finish(.openFailed)
}

while true {
    if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
        _ = flock(descriptor, LOCK_UN)
        _ = close(descriptor)
        finish(.acquired)
    }

    if errno == EINTR {
        continue
    }

    let failure = errno
    _ = close(descriptor)
    if failure == EWOULDBLOCK || failure == EAGAIN {
        finish(.busy)
    }
    finish(.lockFailed)
}
