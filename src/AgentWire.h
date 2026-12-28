#pragma once
#import <Foundation/Foundation.h>
#import <libproc.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <sys/stat.h>
#import <unistd.h>

// Only the two executables in this copy of the bundle can exchange decisions.
// Do not accept a reply from a same-user process that bound a stale socket.
static inline BOOL AgentPeer(int fd, NSString *name) {
    uid_t uid;
    gid_t group;
    pid_t pid;
    socklen_t length = sizeof(pid);
    char remote[PROC_PIDPATHINFO_MAXSIZE], local[PROC_PIDPATHINFO_MAXSIZE];
    if (getpeereid(fd, &uid, &group) || uid != getuid() ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) ||
        proc_pidpath(pid, remote, sizeof(remote)) <= 0 || proc_pidpath(getpid(), local, sizeof(local)) <= 0)
        return NO;
    NSString *expected = [[@(local) stringByDeletingLastPathComponent] stringByAppendingPathComponent:name];
    return [@(remote) isEqual:expected];
}

static inline BOOL AgentAddress(struct sockaddr_un *addr, int testPID) {
    NSString *dir = [NSString stringWithFormat:@"/tmp/dev.blotch.app.%u", getuid()];
    struct stat st;
    const char *folder = dir.fileSystemRepresentation;
    if ((mkdir(folder, 0700) && errno != EEXIST) || lstat(folder, &st) || !S_ISDIR(st.st_mode) ||
        st.st_uid != getuid() || (st.st_mode & 077))
        return NO;
    NSString *path = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"requests-%d", testPID]];
    *addr = (struct sockaddr_un){.sun_family = AF_UNIX, .sun_len = sizeof(*addr)};
    return strlcpy(addr->sun_path, path.fileSystemRepresentation, sizeof(addr->sun_path)) <
           sizeof(addr->sun_path);
}

static inline NSData *AgentPacket(NSDictionary *d) {
    NSMutableData *packet = [[NSJSONSerialization dataWithJSONObject:d options:0 error:nil] mutableCopy];
    [packet appendBytes:"\n" length:1];
    return packet;
}
static inline NSString *AgentString(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}
