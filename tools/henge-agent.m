// Runs inside macOS on a Henge virtual Mac, as a LaunchAgent. It keeps the clipboard in step with the device,
// and keeps the shared folder mounted. It talks to host/share.c at 10.0.2.4, which only exists inside Henge.
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <arpa/inet.h>
#include <libproc.h>
#include <mach/mach.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>

#define HOST "10.0.2.4"

static int send_all(int fd, const void *p, size_t n) {
    const char *c = p;
    while (n) {
        ssize_t w = send(fd, c, n, 0);
        if (w <= 0) return -1;
        c += w, n -= (size_t)w;
    }
    return 0;
}

// One request on its own connection. A plain socket: the server is ours, and URLSession refuses plain HTTP.
static NSData *request(NSString *method, NSString *path, NSData *body, int *status, unsigned long *seq) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return nil;
    struct timeval timeout = {.tv_sec = 40};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
    int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons(80)};
    inet_pton(AF_INET, HOST, &addr.sin_addr);
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0) {
        close(fd);
        return nil;
    }
    NSString *head = [NSString stringWithFormat:@"%@ %@ HTTP/1.1\r\nHost: " HOST "\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n", method, path,
                                                (unsigned long)body.length];
    const char *text = head.UTF8String;
    if (send_all(fd, text, strlen(text)) != 0 || (body.length && send_all(fd, body.bytes, body.length) != 0)) {
        close(fd);
        return nil;
    }
    NSMutableData *all = [NSMutableData data];
    char piece[16384];
    for (;;) {
        ssize_t got = recv(fd, piece, sizeof piece, 0);
        if (got <= 0) break;
        [all appendBytes:piece length:(NSUInteger)got];
    }
    close(fd);
    NSRange end = [all rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, all.length)];
    if (end.location == NSNotFound) return nil;
    NSString *headers = [[NSString alloc] initWithData:[all subdataWithRange:NSMakeRange(0, end.location)] encoding:NSUTF8StringEncoding];
    if (sscanf(headers.UTF8String, "HTTP/1.1 %d", status) != 1) return nil;
    NSRange found = [headers rangeOfString:@"X-Henge-Seq: "];
    if (found.location != NSNotFound && seq) *seq = strtoul(headers.UTF8String + NSMaxRange(found), NULL, 10);
    NSUInteger start = NSMaxRange(end);
    return [all subdataWithRange:NSMakeRange(start, all.length - start)];
}

static NSInteger lastChange;

// The device's clipboard, as it changes. The server holds each request until there is something new.
static void followDevice(void) {
    unsigned long seq = 0;
    for (BOOL first = YES;; first = NO) {
        int status = 0;
        unsigned long now = seq;
        NSData *body = request(@"GET", [NSString stringWithFormat:@"/.henge/clipboard?since=%lu", first ? ULONG_MAX >> 1 : seq], nil, &status, &now);
        if (!body) {
            sleep(5);
            continue;
        }
        BOOL news = !first && status == 200 && now != seq;
        seq = now; // what the device had before this helper started isn't news
        if (!news) continue;
        NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
        if (!text) continue;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSPasteboard *board = NSPasteboard.generalPasteboard;
            [board clearContents];
            [board setString:text forType:NSPasteboardTypeString];
            lastChange = board.changeCount;
        });
    }
}

// The same for pictures, on a thread and a lane of their own.
static void followImages(void) {
    unsigned long seq = 0;
    for (BOOL first = YES;; first = NO) {
        @autoreleasepool {
            int status = 0;
            unsigned long now = seq;
            NSData *body = request(@"GET", [NSString stringWithFormat:@"/.henge/image?since=%lu", first ? ULONG_MAX >> 1 : seq], nil, &status, &now);
            if (!body || status == 404) { // not reachable, or a Henge without pictures
                sleep(status == 404 ? 60 : 5);
                continue;
            }
            BOOL news = !first && status == 200 && now != seq && body.length;
            seq = now;
            if (!news) continue;
            NSImage *image = [[NSImage alloc] initWithData:body];
            if (!image) continue;
            dispatch_async(dispatch_get_main_queue(), ^{
                NSPasteboard *board = NSPasteboard.generalPasteboard;
                [board clearContents];
                [board setData:body forType:NSPasteboardTypePNG];
                NSData *tiff = image.TIFFRepresentation; // for apps that take nothing else
                if (tiff) [board setData:tiff forType:NSPasteboardTypeTIFF];
                lastChange = board.changeCount;
            });
        }
    }
}

// The Mac's clipboard goes to the device, unless the app that copied it marked it as secret. Text if it has any, else
// a picture. Files copied in the Finder are neither: their icon is not what was meant.
static void checkClipboard(void) {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    if (board.changeCount == lastChange) return;
    lastChange = board.changeCount;
    if ([board.types containsObject:@"org.nspasteboard.ConcealedType"]) return;
    NSString *path = @"/.henge/clipboard";
    NSData *data = [[board stringForType:NSPasteboardTypeString] dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length && ![board.types containsObject:NSPasteboardTypeFileURL]) {
        path = @"/.henge/image";
        data = [board dataForType:NSPasteboardTypePNG];
        if (!data.length) {
            NSData *tiff = [board dataForType:NSPasteboardTypeTIFF];
            if (tiff.length) data = [[NSBitmapImageRep imageRepWithData:tiff] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        }
        if (data.length > 64u << 20) data = nil;
    }
    if (!data.length) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        int status = 0;
        request(@"PUT", path, data, &status, NULL);
    });
}

// ---- what Henge asks for: a few fixed things, each done here in macOS ----

static dispatch_queue_t worker; // one at a time: cleaning Xcode can take minutes
static dispatch_queue_t reporter;
static NSString *spotlight; // "on", "off" or "denied": what the last request came to

static void report(NSDictionary *what) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:what options:0 error:NULL];
    if (!json) return;
    int status = 0;
    request(@"PUT", @"/.henge/report", json, &status, NULL);
}

static int run(NSString *tool, NSArray<NSString *> *arguments) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:tool];
    task.arguments = arguments;
    task.standardInput = task.standardOutput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:NULL]) return -1;
    [task waitUntilExit];
    return task.terminationStatus;
}

// The same event as the Apple menu's Shut Down, once confirmed: each app is asked to quit, and can ask to save.
// macOS asks the person once whether this helper may control loginwindow.
static void shutDown(void) {
    __attribute__((objc_precise_lifetime)) NSAppleEventDescriptor *loginwindow = [NSAppleEventDescriptor descriptorWithBundleIdentifier:@"com.apple.loginwindow"];
    AEDesc target = *loginwindow.aeDesc;
    OSStatus allowed = AEDeterminePermissionToAutomateTarget(&target, kCoreEventClass, kAEShutDown, false);
    if (allowed == errAEEventWouldRequireUserConsent) {
        report(@{@"kind" : @"shutdown", @"state" : @"consent"});
        allowed = AEDeterminePermissionToAutomateTarget(&target, kCoreEventClass, kAEShutDown, true);
    }
    OSStatus result = allowed;
    if (allowed == noErr) {
        NSAppleEventDescriptor *event = [NSAppleEventDescriptor appleEventWithEventClass:kCoreEventClass
                                                                                 eventID:kAEShutDown
                                                                        targetDescriptor:loginwindow
                                                                                returnID:kAutoGenerateReturnID
                                                                           transactionID:kAnyTransactionID];
        result = AESendMessage(event.aeDesc, NULL, kAENoReply | kAENeverInteract, kAEDefaultTimeout);
    }
    report(@{@"kind" : @"shutdown", @"state" : result == noErr ? @"asked" : @"failed", @"code" : @(result)});
}

// What Xcode makes again by itself when it needs it. Never archives, nor anything of a project's own.
static NSDictionary<NSString *, NSString *> *xcodeFolders(void) {
    NSString *developer = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Developer"];
    return @{
        @"derived" : [developer stringByAppendingPathComponent:@"Xcode/DerivedData"],
        @"support" : [developer stringByAppendingPathComponent:@"Xcode/iOS DeviceSupport"],
        @"caches" : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/com.apple.dt.Xcode"],
        @"simcaches" : [developer stringByAppendingPathComponent:@"CoreSimulator/Caches"],
    };
}

static unsigned long long sizeOf(NSString *folder) {
    unsigned long long total = 0;
    NSArray *keys = @[ NSURLTotalFileAllocatedSizeKey ];
    NSDirectoryEnumerator *all = [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:folder]
                                                    includingPropertiesForKeys:keys
                                                                       options:0
                                                                  errorHandler:^BOOL(NSURL *url, NSError *error) { (void)url, (void)error; return YES; }];
    for (NSURL *url in all) @autoreleasepool {
            NSNumber *size = nil;
            if ([url getResourceValue:&size forKey:NSURLTotalFileAllocatedSizeKey error:NULL]) total += size.unsignedLongLongValue;
        }
    return total;
}

static void scanXcode(NSNumber *freed) {
    NSMutableArray *items = [NSMutableArray array];
    [xcodeFolders() enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *folder, BOOL *stop) {
        (void)stop;
        [items addObject:@{@"id" : name, @"bytes" : @(sizeOf(folder))}];
    }];
    NSMutableDictionary *answer = [@{@"kind" : @"xcode", @"items" : items} mutableCopy];
    if (freed) answer[@"freed"] = freed;
    report(answer);
}

static void cleanXcode(NSArray<NSString *> *names) {
    unsigned long long freed = 0;
    for (NSString *name in names) {
        if ([name isEqualToString:@"simulators"]) { // those whose iOS is no longer installed
            run(@"/usr/bin/xcrun", @[ @"simctl", @"delete", @"unavailable" ]);
            continue;
        }
        NSString *folder = xcodeFolders()[name];
        if (!folder) continue;
        unsigned long long before = sizeOf(folder);
        NSFileManager *files = NSFileManager.defaultManager;
        for (NSString *item in [files contentsOfDirectoryAtPath:folder error:NULL])
            [files removeItemAtPath:[folder stringByAppendingPathComponent:item] error:NULL];
        unsigned long long after = sizeOf(folder);
        if (before > after) freed += before - after;
    }
    scanXcode(@(freed));
}

static BOOL spotlightIsOff(void) {
    NSTask *task = [NSTask new];
    NSPipe *pipe = [NSPipe pipe];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/mdutil"];
    task.arguments = @[ @"-s", @"/" ];
    task.standardInput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = pipe;
    if (![task launchAndReturnError:NULL]) return NO;
    NSData *said = [pipe.fileHandleForReading readDataToEndOfFileAndReturnError:NULL];
    [task waitUntilExit];
    return said && [[[NSString alloc] initWithData:said encoding:NSUTF8StringEncoding] containsString:@"disabled"];
}

static void setSpotlight(BOOL on) {
    if (!on && spotlightIsOff()) {
        @synchronized(worker) { spotlight = @"already"; }
        return;
    }
    int done = run(@"/usr/bin/sudo", @[ @"-n", @"/usr/bin/mdutil", @"-a", @"-i", on ? @"on" : @"off" ]);
    @synchronized(worker) { spotlight = done == 0 ? (on ? @"on" : @"off") : @"denied"; }
}

// ---- GitHub's runners on this Mac ----

static NSString *tail(NSString *path, unsigned long long most) {
    NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
    unsigned long long end = 0;
    if (![file seekToEndReturningOffset:&end error:NULL]) return nil;
    [file seekToOffset:end > most ? end - most : 0 error:NULL];
    NSData *data = [file readDataToEndOfFileAndReturnError:NULL];
    [file closeAndReturnError:NULL];
    // Latin-1 takes a piece cut in the middle of a character.
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
}

static NSString *match(NSString *text, NSString *pattern, BOOL last) {
    if (!text) return nil;
    NSRegularExpression *find = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:NULL];
    NSArray<NSTextCheckingResult *> *all = [find matchesInString:text options:0 range:NSMakeRange(0, text.length)];
    NSTextCheckingResult *one = last ? all.lastObject : all.firstObject;
    return one ? [text substringWithRange:[one rangeAtIndex:1]] : nil;
}

// The newest of the runner's logs of one kind: their names have the time they were started.
static NSString *newestLog(NSString *root, NSString *prefix) {
    NSString *folder = [root stringByAppendingPathComponent:@"_diag"], *newest = nil;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL])
        if ([name hasPrefix:prefix] && (!newest || [name compare:newest] == NSOrderedDescending)) newest = name;
    return newest ? [folder stringByAppendingPathComponent:newest] : nil;
}

// What a job's Worker log says so far: how many steps it has started, and when the last one did. Read on from where the
// last look stopped, since the log of a long build grows to megabytes.
static NSMutableDictionary<NSString *, NSDictionary *> *stepCounts;

static NSDictionary *stepsSoFar(NSString *log) {
    if (!stepCounts) stepCounts = [NSMutableDictionary dictionary];
    NSDictionary *was = stepCounts[log];
    unsigned long long offset = [was[@"offset"] unsignedLongLongValue];
    int steps = [was[@"steps"] intValue];
    double start = [was[@"start"] doubleValue];
    NSString *step = was[@"step"];
    NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:log];
    unsigned long long end = 0;
    if (!file || ![file seekToEndReturningOffset:&end error:NULL]) return was;
    if (end < offset) offset = 0, steps = 0, start = 0, step = nil; // a new log by the same name
    [file seekToOffset:offset error:NULL];
    NSData *data = [file readDataUpToLength:(NSUInteger)MIN(end - offset, 64ull << 20) error:NULL];
    [file closeAndReturnError:NULL];
    // Only up to the last whole line: the rest is read next time.
    const char *bytes = data.bytes;
    NSUInteger whole = data.length;
    while (whole && bytes[whole - 1] != '\n') whole--;
    NSString *text = [[NSString alloc] initWithBytes:bytes length:whole encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithBytes:bytes length:whole encoding:NSISOLatin1StringEncoding];
    if (text.length) {
        NSRegularExpression *find = [NSRegularExpression
            regularExpressionWithPattern:@"^(?:\\[(\\d{4}-\\d\\d-\\d\\d \\d\\d:\\d\\d:\\d\\d)Z[^\\]\n]*\\] )?.*Processing step: DisplayName='([^'\n]+)'"
                                 options:NSRegularExpressionAnchorsMatchLines error:NULL];
        NSDateFormatter *utc = [NSDateFormatter new];
        utc.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        utc.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
        utc.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        for (NSTextCheckingResult *one in [find matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
            steps++;
            step = [text substringWithRange:[one rangeAtIndex:2]];
            NSRange stamp = [one rangeAtIndex:1];
            start = stamp.location != NSNotFound ? [utc dateFromString:[text substringWithRange:stamp]].timeIntervalSince1970 : NSDate.date.timeIntervalSince1970;
        }
    }
    NSMutableDictionary *now = [@{@"offset" : @(offset + whole), @"steps" : @(steps), @"start" : @(start)} mutableCopy];
    if (step) now[@"step"] = step;
    stepCounts[log] = now;
    return now;
}

// ---- what Xcode and its tools are doing ----

typedef struct {
    pid_t pid, ppid;
    double start;
    char path[PROC_PIDPATHINFO_MAXSIZE];
} Proc;

static NSArray<NSString *> *argumentsOf(pid_t pid) {
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0 || size < sizeof(int)) return @[];
    NSMutableData *buffer = [NSMutableData dataWithLength:size];
    if (sysctl(mib, 3, buffer.mutableBytes, &size, NULL, 0) != 0) return @[];
    const char *p = buffer.bytes, *end = p + size;
    int argc = 0;
    memcpy(&argc, p, sizeof argc);
    p += sizeof argc;
    p += strnlen(p, (size_t)(end - p)); // the executable's path, then padding
    while (p < end && !*p) p++;
    NSMutableArray *all = [NSMutableArray array];
    for (int i = 0; i < argc && p < end; i++) {
        size_t n = strnlen(p, (size_t)(end - p));
        [all addObject:[[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""];
        p += n + 1;
    }
    return all;
}

static NSString *after(NSArray<NSString *> *args, NSString *flag) {
    NSUInteger i = [args indexOfObject:flag];
    return i != NSNotFound && i + 1 < args.count ? args[i + 1] : nil;
}

// What xcodebuild was asked to do, as Henge names it.
static NSString *xcodebuildPhase(NSArray<NSString *> *args) {
    if ([args containsObject:@"-exportArchive"]) {
        // Exporting to App Store Connect with destination upload sends it as well.
        NSString *options = after(args, @"-exportOptionsPlist");
        NSDictionary *plist = options ? [NSDictionary dictionaryWithContentsOfFile:options] : nil;
        return [plist[@"destination"] isEqual:@"upload"] ? @"upload" : @"export";
    }
    if ([args containsObject:@"-resolvePackageDependencies"]) return @"packages";
    if ([args containsObject:@"-showBuildSettings"] || [args containsObject:@"-list"] || [args containsObject:@"-version"]) return nil;
    for (NSString *one in @[ @"archive", @"test", @"build-for-testing", @"test-without-building", @"analyze", @"clean", @"docbuild" ])
        if ([args containsObject:one]) return [one hasPrefix:@"test"] || [one hasSuffix:@"testing"] ? @"test" : one;
    return @"build";
}

// One entry for each thing Xcode or its tools are doing: a build, an archive, an upload. Those under a runner's job say
// which runner; the rest say whether Xcode or something else (Terminal, a script) started them.
static NSArray *xcodeWork(NSDictionary<NSString *, NSString *> *runnerNames) {
    int room = proc_listallpids(NULL, 0);
    if (room <= 0) return @[];
    NSMutableData *buffer = [NSMutableData dataWithLength:(NSUInteger)(room + 64) * sizeof(pid_t)];
    pid_t *pids = buffer.mutableBytes;
    int count = proc_listallpids(pids, (int)buffer.length);
    NSMutableData *table = [NSMutableData dataWithLength:(NSUInteger)MAX(count, 1) * sizeof(Proc)];
    Proc *all = table.mutableBytes;
    int n = 0;
    NSMutableDictionary<NSNumber *, NSNumber *> *at = [NSMutableDictionary dictionary];
    for (int i = 0; i < count; i++) {
        struct proc_bsdinfo info;
        if (proc_pidinfo(pids[i], PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) continue;
        Proc *p = &all[n];
        if (proc_pidpath(pids[i], p->path, sizeof p->path) <= 0) continue;
        p->pid = pids[i], p->ppid = (pid_t)info.pbi_ppid;
        p->start = info.pbi_start_tvsec + info.pbi_start_tvusec / 1e6;
        at[@(p->pid)] = @(n++);
    }
    NSMutableDictionary<NSNumber *, NSMutableArray<NSNumber *> *> *children = [NSMutableDictionary dictionary];
    for (int i = 0; i < n; i++) {
        NSMutableArray *list = children[@(all[i].ppid)];
        if (!list) {
            list = [NSMutableArray array];
            children[@(all[i].ppid)] = list;
        }
        [list addObject:@(i)];
    }
    NSString *(^nameOf)(int) = ^NSString *(int i) { return @(all[i].path).lastPathComponent; };

    // What its descendants are doing right now.
    NSDictionary *(^activity)(int) = ^NSDictionary *(int root) {
        int compiling = 0;
        BOOL linking = NO, signing = NO, resources = NO;
        NSMutableArray<NSNumber *> *todo = [children[@(all[root].pid)] mutableCopy] ?: [NSMutableArray array];
        while (todo.count) {
            int i = todo.lastObject.intValue;
            [todo removeLastObject];
            NSString *name = nameOf(i);
            if ([name isEqualToString:@"swift-frontend"] || [name isEqualToString:@"clang"] || [name isEqualToString:@"clang++"] ||
                [name isEqualToString:@"swiftc"] || [name isEqualToString:@"cc"])
                compiling++;
            else if ([name isEqualToString:@"ld"] || [name isEqualToString:@"ld64"] || [name hasPrefix:@"ld-"] || [name isEqualToString:@"libtool"])
                linking = YES;
            else if ([name isEqualToString:@"codesign"])
                signing = YES;
            else if ([name isEqualToString:@"actool"] || [name isEqualToString:@"ibtool"] || [name isEqualToString:@"ictool"])
                resources = YES;
            [todo addObjectsFromArray:children[@(all[i].pid)] ?: @[]];
        }
        NSMutableDictionary *what = [NSMutableDictionary dictionary];
        if (compiling) what[@"activity"] = @"compiling", what[@"files"] = @(compiling);
        else if (linking) what[@"activity"] = @"linking";
        else if (signing) what[@"activity"] = @"signing";
        else if (resources) what[@"activity"] = @"resources";
        return what;
    };

    // Who started it: a runner (by its folder), Xcode, or something else.
    NSString *(^ownerOf)(int, NSString *__autoreleasing *) = ^NSString *(int i, NSString *__autoreleasing *runner) {
        for (int up = 0, j = i; up < 64; up++) {
            NSNumber *parent = at[@(all[j].ppid)];
            if (!parent) break;
            j = parent.intValue;
            NSString *path = @(all[j].path);
            if ([path hasSuffix:@"/Runner.Worker"]) {
                *runner = runnerNames[path.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent];
                return @"runner";
            }
            if ([path hasSuffix:@"/Contents/MacOS/Xcode"]) return @"xcode";
        }
        return @"other";
    };

    NSMutableArray *found = [NSMutableArray array];
    NSMutableSet<NSNumber *> *taken = [NSMutableSet set];
    double now = NSDate.date.timeIntervalSince1970;
    void (^add)(int, NSString *, NSString *) = ^(int i, NSString *phase, NSString *target) {
        NSString *runner = nil, *from = ownerOf(i, &runner);
        NSMutableDictionary *one = [@{@"phase" : phase, @"from" : from, @"seconds" : @((int)MAX(0, now - all[i].start))} mutableCopy];
        if (runner) one[@"runner"] = runner;
        if (target.length) one[@"target"] = target;
        [one addEntriesFromDictionary:activity(i)];
        [found addObject:one];
        [taken addObject:@(all[i].pid)];
    };
    BOOL (^inside)(int) = ^BOOL(int i) { // under something already listed
        for (int up = 0, j = i; up < 64; up++) {
            NSNumber *parent = at[@(all[j].ppid)];
            if (!parent) return NO;
            j = parent.intValue;
            if ([taken containsObject:@(all[j].pid)]) return YES;
        }
        return NO;
    };

    // Outermost first, so a tool run by another one is described by the outer one.
    NSMutableArray<NSNumber *> *order = [NSMutableArray array];
    for (int i = 0; i < n; i++) [order addObject:@(i)];
    [order sortUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return all[a.intValue].start < all[b.intValue].start ? NSOrderedAscending : all[a.intValue].start > all[b.intValue].start ? NSOrderedDescending : NSOrderedSame;
    }];
    for (NSNumber *index in order) {
        int i = index.intValue;
        NSString *name = nameOf(i);
        BOOL tool = [@[ @"xcodebuild", @"altool", @"notarytool", @"iTMSTransporter", @"xcodegen", @"swift-build", @"swift-package" ] containsObject:name];
        if (!tool || inside(i)) continue;
        NSArray<NSString *> *args = argumentsOf(all[i].pid);
        NSString *where = after(args, @"-project") ?: after(args, @"-workspace") ?: after(args, @"-archivePath");
        NSString *target = after(args, @"-scheme") ?: where.lastPathComponent.stringByDeletingPathExtension;
        if ([name isEqualToString:@"xcodebuild"]) {
            NSString *phase = xcodebuildPhase(args);
            if (phase) add(i, phase, target);
        } else if ([name isEqualToString:@"altool"]) {
            BOOL upload = [args containsObject:@"--upload-app"] || [args containsObject:@"--upload-package"] || [args containsObject:@"--upload-hosted-content"];
            NSString *file = after(args, @"-f") ?: after(args, @"--file");
            if (upload || [args containsObject:@"--validate-app"]) add(i, upload ? @"upload" : @"validate", file.lastPathComponent);
        } else if ([name isEqualToString:@"notarytool"]) {
            if ([args containsObject:@"submit"]) add(i, @"notarize", nil);
        } else if ([name isEqualToString:@"iTMSTransporter"]) {
            add(i, @"upload", nil);
        } else if ([name isEqualToString:@"xcodegen"]) {
            add(i, @"project", nil);
        } else {
            add(i, @"swiftpm", nil);
        }
    }
    // Xcode's own builds: its build service, while it has work under it.
    for (int i = 0; i < n; i++) {
        NSString *name = nameOf(i);
        if (![name isEqualToString:@"SWBBuildService"] && ![name isEqualToString:@"XCBBuildService"]) continue;
        if (inside(i) || ![activity(i)[@"activity"] length]) continue;
        NSString *runner = nil;
        if (![ownerOf(i, &runner) isEqualToString:@"xcode"]) continue;
        add(i, @"build", nil);
    }
    // Under a runner, with no Xcode tool in it: make and the compilers (Henge's engine, say).
    for (int i = 0; i < n; i++) {
        if (![nameOf(i) isEqualToString:@"make"] || inside(i)) continue;
        NSString *runner = nil;
        if (![ownerOf(i, &runner) isEqualToString:@"runner"] || ![activity(i)[@"activity"] length]) continue;
        add(i, @"make", nil);
    }
    return found;
}

static NSArray *runners(void) {
    int room = proc_listallpids(NULL, 0);
    if (room <= 0) return @[];
    NSMutableData *buffer = [NSMutableData dataWithLength:(NSUInteger)(room + 64) * sizeof(pid_t)];
    pid_t *pids = buffer.mutableBytes;
    int count = proc_listallpids(pids, (int)buffer.length);
    NSMutableSet *listening = [NSMutableSet set], *working = [NSMutableSet set];
    for (int i = 0; i < count; i++) {
        char path[PROC_PIDPATHINFO_MAXSIZE];
        if (proc_pidpath(pids[i], path, sizeof path) <= 0) continue;
        NSString *tool = @(path);
        BOOL listener = [tool hasSuffix:@"/Runner.Listener"];
        if (!listener && ![tool hasSuffix:@"/Runner.Worker"]) continue;
        [listener ? listening : working addObject:tool.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent];
    }
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *root in [listening.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *about = [NSString stringWithContentsOfFile:[root stringByAppendingPathComponent:@".runner"] encoding:NSUTF8StringEncoding error:NULL];
        NSMutableDictionary *one = [@{@"name" : match(about, @"\"agentName\"\\s*:\\s*\"([^\"]+)\"", NO) ?: root.lastPathComponent} mutableCopy];
        BOOL busy = [working containsObject:root];
        one[@"busy"] = @(busy);
        NSString *log = newestLog(root, @"Worker_");
        if (busy && log) {
            // The job's description is at the start of the log, the step it is at near the end.
            NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:log];
            NSData *head = [file readDataUpToLength:4 << 20 error:NULL];
            [file closeAndReturnError:NULL];
            NSString *text = head ? ([[NSString alloc] initWithData:head encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:head encoding:NSISOLatin1StringEncoding]) : nil;
            NSString *job = match(text, @"\"jobDisplayName\"\\s*:\\s*\"([^\"]+)\"", NO);
            NSDictionary *steps = stepsSoFar(log);
            NSString *step = steps[@"step"];
            if (job) one[@"job"] = job;
            if (step) one[@"step"] = step;
            one[@"steps"] = steps[@"steps"] ?: @0;
            double now = NSDate.date.timeIntervalSince1970, began = [steps[@"start"] doubleValue];
            if (began > 0) one[@"stepSeconds"] = @((int)MAX(0, now - began));
            NSDate *created = [NSFileManager.defaultManager attributesOfItemAtPath:log error:NULL].fileCreationDate;
            if (created) one[@"jobSeconds"] = @((int)MAX(0, now - created.timeIntervalSince1970));
        } else if (!busy) {
            NSString *line = match(tail(newestLog(root, @"Runner_"), 64 << 10), @"completed with result: (\\w+)", YES);
            if (line) one[@"result"] = line;
        }
        one[@"root"] = root;
        [found addObject:one];
    }
    return found;
}

// How busy the processors were since the last time, 0 to 100.
static int cpuBusy(void) {
    static natural_t before[CPU_STATE_MAX];
    host_cpu_load_info_data_t now;
    mach_msg_type_number_t n = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, (host_info_t)&now, &n) != KERN_SUCCESS) return -1;
    natural_t all = 0, idle = now.cpu_ticks[CPU_STATE_IDLE] - before[CPU_STATE_IDLE];
    for (int i = 0; i < CPU_STATE_MAX; i++) all += now.cpu_ticks[i] - before[i];
    memcpy(before, now.cpu_ticks, sizeof before);
    return all ? (int)(100 - 100ull * idle / all) : -1;
}

static void reportStatus(void) {
    NSMutableArray *list = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *> *names = [NSMutableDictionary dictionary];
    for (NSDictionary *one in runners()) {
        names[one[@"root"]] = one[@"name"];
        NSMutableDictionary *copy = [one mutableCopy];
        [copy removeObjectForKey:@"root"];
        [list addObject:copy];
    }
    NSMutableDictionary *status = [@{@"kind" : @"status", @"cpu" : @(cpuBusy()), @"runners" : list, @"work" : xcodeWork(names)} mutableCopy];
    @synchronized(worker) { if (spotlight) status[@"spotlight"] = spotlight; }
    report(status);
}

// ---- Terminal, for the commands saved in Henge ----

// Earlier set up commands had launchd run this as background work, which a Mac that is just starting leaves for last:
// Henge then took it for missing. From the next log in on, it runs like an app in use.
static void startSoonerNextTime(void) {
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/LaunchAgents/com.henge.agent.plist"];
    NSMutableDictionary *plist = [NSMutableDictionary dictionaryWithContentsOfFile:path];
    if (!plist || ![plist[@"ProcessType"] isEqual:@"Background"]) return;
    plist[@"ProcessType"] = @"Interactive";
    [[NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListXMLFormat_v1_0 options:0 error:NULL] writeToFile:path atomically:YES];
}

static BOOL terminalIsInFront(void) {
    __block BOOL front = NO;
    dispatch_sync(dispatch_get_main_queue(), ^{
        front = [NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier isEqualToString:@"com.apple.Terminal"];
    });
    return front;
}

// Brings Terminal to the front, with a new window if asked, and says so once what is typed will go there.
static void openTerminal(BOOL fresh) {
    NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
    NSURL *terminal = [workspace URLForApplicationWithBundleIdentifier:@"com.apple.Terminal"];
    BOOL ready = !fresh && terminalIsInFront();
    if (!ready && terminal) {
        NSWorkspaceOpenConfiguration *how = [NSWorkspaceOpenConfiguration configuration];
        how.activates = YES;
        dispatch_semaphore_t opened = dispatch_semaphore_create(0);
        __block BOOL failed = NO;
        void (^done)(NSRunningApplication *, NSError *) = ^(NSRunningApplication *app, NSError *error) {
            (void)app;
            failed = error != nil;
            dispatch_semaphore_signal(opened);
        };
        // A folder opens as a new window there.
        if (fresh) [workspace openURLs:@[ [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES] ] withApplicationAtURL:terminal configuration:how completionHandler:done];
        else [workspace openApplicationAtURL:terminal configuration:how completionHandler:done];
        dispatch_semaphore_wait(opened, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
        for (int i = 0; i < 100 && !failed && !(ready = terminalIsInFront()); i++) usleep(100000);
        if (ready) usleep(fresh ? 900000 : 300000); // the window itself, after the app; what is typed before the prompt is kept
    }
    report(@{@"kind" : @"terminal", @"state" : ready ? @"ready" : @"failed"});
}

// ---- keeping up with Henge ----

// Puts the helper this Henge comes with in this one's place, if they differ, and leaves: launchd starts the new one.
static void updateItself(void) {
    NSString *folder = NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent;
    if (![folder.lastPathComponent isEqualToString:@"Henge"]) return; // not as the set up command puts it
    NSString *idFile = [folder stringByAppendingPathComponent:@"agent-id"], *mine = [folder stringByAppendingPathComponent:@"henge-agent"];
    int status = 0;
    NSData *data = request(@"GET", @"/.henge/agent-id", nil, &status, NULL);
    NSString *offered = status == 200 && data.length == 16 ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    NSString *have = [NSString stringWithContentsOfFile:idFile encoding:NSUTF8StringEncoding error:NULL];
    if (!offered || [have isEqualToString:offered]) return;

    NSData *packed = request(@"GET", @"/.henge/agent", nil, &status, NULL);
    NSString *new = [folder stringByAppendingPathComponent:@"henge-agent.new"], *gz = [new stringByAppendingString:@".gz"];
    if (status != 200 || !packed.length || ![packed writeToFile:gz atomically:YES]) return;
    // gunzip checks it is whole; then it has to run here.
    BOOL good = run(@"/usr/bin/gunzip", @[ @"-f", gz ]) == 0 && chmod(new.fileSystemRepresentation, 0755) == 0 && run(new, @[ @"--check" ]) == 0;
    if (good && [offered writeToFile:idFile atomically:YES encoding:NSUTF8StringEncoding error:NULL] &&
        rename(new.fileSystemRepresentation, mine.fileSystemRepresentation) == 0) exit(0);
    unlink(new.fileSystemRepresentation);
    unlink(gz.fileSystemRepresentation);
}

static void act(NSString *ask) {
    if ([ask hasPrefix:@"terminal "]) {
        static dispatch_queue_t terminal;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ terminal = dispatch_queue_create("com.henge.agent.terminal", DISPATCH_QUEUE_SERIAL); });
        dispatch_async(terminal, ^{ @autoreleasepool { openTerminal([ask hasSuffix:@"new"]); } });
        return;
    }
    if ([ask isEqualToString:@"shutdown"]) {
        // Not behind a cleaning that takes its time.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ @autoreleasepool { shutDown(); } });
        return;
    }
    dispatch_async(worker, ^{
        @autoreleasepool {
            if ([ask isEqualToString:@"xcode scan"]) scanXcode(nil);
            else if ([ask hasPrefix:@"xcode clean "]) cleanXcode([[ask substringFromIndex:12] componentsSeparatedByString:@","]);
            else if ([ask isEqualToString:@"spotlight off"] || [ask isEqualToString:@"spotlight on"]) {
                setSpotlight([ask hasSuffix:@"on"]);
                dispatch_async(reporter, ^{ @autoreleasepool { reportStatus(); } });
            }
        }
    });
}

static void followAsks(void) {
    unsigned long seq = 0;
    for (BOOL first = YES;; first = NO) {
        @autoreleasepool {
            int status = 0;
            unsigned long now = seq;
            NSData *body = request(@"GET", [NSString stringWithFormat:@"/.henge/ask?since=%lu", first ? ULONG_MAX >> 1 : seq], nil, &status, &now);
            if (!body || status == 404) { // not reachable, or a Henge without this
                sleep(status == 404 ? 60 : 5);
                continue;
            }
            BOOL news = !first && status == 200 && now != seq && body.length;
            seq = now;
            if (news) act([[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] ?: @"");
        }
    }
}

static NSString *mountPoint(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@"Henge"]; }

// The shared folder, at ~/Henge. mount_webdav needs an empty folder it owns, and is a no-op failure if it is mounted.
static void keepMounted(void) {
    NSString *point = mountPoint();
    [NSFileManager.defaultManager createDirectoryAtPath:point withIntermediateDirectories:YES attributes:nil error:NULL];
    struct stat folder, parent;
    if (stat(point.fileSystemRepresentation, &folder) != 0 || stat(NSHomeDirectory().fileSystemRepresentation, &parent) != 0) return;
    if (folder.st_dev != parent.st_dev) return; // already something else's volume: mounted
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/sbin/mount_webdav"];
    task.arguments = @[ @"-S", @"-v", @"Henge", @"http://" HOST "/", point ];
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    [task launchAndReturnError:NULL];
}

int main(int argc, char **argv) {
    if (argc > 1 && !strcmp(argv[1], "--check")) return 0; // updateItself asks a new one whether it runs at all
    @autoreleasepool {
        lastChange = NSPasteboard.generalPasteboard.changeCount;
        startSoonerNextTime();
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ followDevice(); });
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ followImages(); });
        worker = dispatch_queue_create("com.henge.agent.worker", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_UTILITY, 0));
        reporter = dispatch_queue_create("com.henge.agent.reporter", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_UTILITY, 0));
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ followAsks(); });
        // On the worker's queue, so never in the middle of something it was asked for.
        dispatch_source_t update = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, worker);
        dispatch_source_set_timer(update, DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC, 5 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(update, ^{ @autoreleasepool { updateItself(); } });
        dispatch_resume(update);
        dispatch_source_t beat = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, reporter);
        dispatch_source_set_timer(beat, DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC, 2 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(beat, ^{ @autoreleasepool { reportStatus(); } });
        dispatch_resume(beat);
        keepMounted();
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) { (void)timer; checkClipboard(); }];
        [NSTimer scheduledTimerWithTimeInterval:30 repeats:YES block:^(NSTimer *timer) { (void)timer; keepMounted(); }];
        [NSRunLoop.mainRunLoop run];
    }
    return 0;
}
