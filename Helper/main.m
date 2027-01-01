#import "../Sources/Config.h"
#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

enum { MaxFilterBundles = 1024 };

static void SanitizeStandardFDs(void) {
    int fd;
    while ((fd = open("/dev/null", O_RDWR)) >= 0 && fd <= 2) {}
    if (fd > 2) close(fd);
}

#ifndef SL_TEST_HELPER
static NSString *InstalledFilterPath(void) {
    char path[PATH_MAX], resolved[PATH_MAX];
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size) || !realpath(path, resolved)) return nil;
    NSString *executable = [NSString stringWithUTF8String:resolved];
    NSString *suffix = @"/usr/libexec/stillline-filter";
    if (![executable hasPrefix:@"/"] || ![executable hasSuffix:suffix]) return nil;
    NSString *root = [executable substringToIndex:executable.length - suffix.length];
    return [root stringByAppendingString:@"/Library/MobileSubstrate/DynamicLibraries/Stillline.plist"];
}
#endif

// ElleKit (rootless) and libhooker (rootful) install DynamicLibraries as a
// root-owned symlink to usr/lib/TweakInject. Accept only that exact layout.
static NSString *ResolveFilterDirectory(NSString *directory) {
    if (!directory.length) return nil;
    const char *path = directory.fileSystemRepresentation;
    struct stat st;
    if (lstat(path, &st)) return nil;
    if (S_ISDIR(st.st_mode)) return directory;
    if (!S_ISLNK(st.st_mode)) return nil;
#ifndef SL_TEST_HELPER
    if (st.st_uid != 0) return nil;
#endif
    NSString *suffix = @"/Library/MobileSubstrate/DynamicLibraries";
    if (![directory hasSuffix:suffix]) return nil;
    NSString *root = [directory substringToIndex:directory.length - suffix.length];
    char resolved[PATH_MAX], expectedA[PATH_MAX], expectedB[PATH_MAX];
    if (!realpath(path, resolved)) return nil;
    NSString *candA = [root stringByAppendingString:@"/usr/lib/TweakInject"];
    NSString *candB = [root stringByAppendingString:@"/Library/TweakInject"];
    BOOL matchA = realpath(candA.fileSystemRepresentation, expectedA) && !strcmp(resolved, expectedA);
    BOOL matchB = realpath(candB.fileSystemRepresentation, expectedB) && !strcmp(resolved, expectedB);
    if (!matchA && !matchB) return nil;
    return [NSString stringWithUTF8String:resolved];
}

// Pin the directory for the lifetime of this single-purpose process. All
// subsequent operations use relative names, even if an ancestor is renamed.
static BOOL EnterDirectory(NSString *directory) {
    NSString *target = ResolveFilterDirectory(directory);
    if (!target.length) return NO;
    const char *path = target.fileSystemRepresentation;
    struct stat before, opened;
    if (lstat(path, &before) || !S_ISDIR(before.st_mode)) return NO;
#ifndef SL_TEST_HELPER
    if (before.st_uid != 0 || (before.st_mode & (S_IWGRP | S_IWOTH))) return NO;
#endif
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (fd < 0) return NO;
    BOOL ok = !fstat(fd, &opened) && before.st_dev == opened.st_dev &&
              before.st_ino == opened.st_ino && !fchdir(fd);
    close(fd);
    return ok;
}

static BOOL ReplaceFilter(NSString *output, NSData *data) {
    if (!EnterDirectory(output.stringByDeletingLastPathComponent)) return NO;
    const char *name = output.lastPathComponent.fileSystemRepresentation;
    struct stat existing;
    if (lstat(name, &existing) == 0) {
        if (!S_ISREG(existing.st_mode)) return NO;
    } else if (errno != ENOENT) {
        return NO;
    }

    char temp[] = "Stillline.plist.XXXXXX";
    int fd = mkstemp(temp);
    if (fd < 0) return NO;
    BOOL ok = fchmod(fd, 0644) == 0;
#ifndef SL_TEST_HELPER
    ok = ok && fchown(fd, 0, 0) == 0;
#endif
    const uint8_t *bytes = data.bytes;
    size_t left = data.length;
    while (ok && left) {
        ssize_t written = write(fd, bytes, left);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) break;
        bytes += written;
        left -= written;
    }
    ok = ok && !left && fsync(fd) == 0;
    if (close(fd)) ok = NO;
    if (ok && rename(temp, name) == 0) return YES;
    unlink(temp);
    return NO;
}

static int Fail(const char *reason) {
    fprintf(stderr, "stillline-filter: %s\n", reason);
    return 1;
}

int main(int argc, char **argv) {
    SanitizeStandardFDs();
    umask(022);
    @autoreleasepool {
        NSString *output = nil;
        int i = 1;
#ifdef SL_TEST_HELPER
        if (i + 1 < argc && !strcmp(argv[i], "--output")) {
            output = [NSString stringWithUTF8String:argv[i + 1]];
            i += 2;
        }
#else
        output = InstalledFilterPath();
        if (setgid(0) || setuid(0)) return Fail("root privileges required");
#endif
        if (!output.length) return Fail("invalid installation path");
        if (i + 1 >= argc || strcmp(argv[i], "--bar-mode")) return Fail("expected --bar-mode");
        const char *mode = argv[i + 1];
        SLBarModeSetting setting;
        if (!strcmp(mode, "smart")) setting = SLBarModeSmart;
        else if (!strcmp(mode, "always")) setting = SLBarModeAlways;
        else if (!strcmp(mode, "auto")) setting = SLBarModeAuto;
        else return Fail("invalid bar mode");
        i += 2;
        if (i < argc && !strcmp(argv[i], "--")) i++;
        if (argc - i > MaxFilterBundles) return Fail("too many bundle identifiers");
        NSMutableArray *apps = [NSMutableArray array];
        for (; i < argc; i++) {
            NSString *bundle = [NSString stringWithUTF8String:argv[i]];
            if (!bundle || !SLIsAllowedFilterBundleID(bundle)) return Fail("invalid bundle identifier");
            [apps addObject:bundle];
        }
        NSArray *sanitized = SLSanitizeFilterBundleIDs(apps);
        if (sanitized.count != [NSSet setWithArray:apps].count) return Fail("invalid application list");
        NSData *data = SLFilterPlistDataForBundles(sanitized, setting, NULL);
        if (!data.length || !ReplaceFilter(output, data)) return Fail("could not update filter");
        return 0;
    }
}
