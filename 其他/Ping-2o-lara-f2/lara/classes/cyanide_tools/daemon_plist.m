//
//  daemon_plist.m
//  lara
//
//  Launchd disabled.plist batch writer for the Daemon Manager port.
//  Uses lara's existing VFS overwrite primitive (vfs_overwritefile), so it
//  requires mgr.vfsready. No offsets or private kernel calls live here.
//

#import <Foundation/Foundation.h>
#import <errno.h>
#import <fcntl.h>
#import <stdbool.h>
#import <stdio.h>
#import <string.h>
#import <unistd.h>
#import "../../kexploit/pe/vfs.h"

static const char *kCyDaemonPlistPath = "/private/var/db/com.apple.xpc.launchd/disabled.plist";

static bool cy_daemon_read_plist(NSData **outData, NSMutableDictionary **outPlist) {
    NSData *orig = [NSData dataWithContentsOfFile:@(kCyDaemonPlistPath)];
    if (!orig) {
        printf("[DAEMONS] read disabled.plist failed errno=%d\n", errno);
        return false;
    }
    NSMutableDictionary *plist = nil;
    if (orig.length > 0) {
        id obj = [NSPropertyListSerialization propertyListWithData:orig
                                                           options:NSPropertyListMutableContainersAndLeaves
                                                            format:nil
                                                             error:nil];
        if ([obj isKindOfClass:NSMutableDictionary.class]) plist = obj;
    }
    if (!plist) plist = [NSMutableDictionary dictionary];
    if (outData) *outData = orig;
    if (outPlist) *outPlist = plist;
    return true;
}

bool cy_daemon_plist_apply_json(const char *changes_json) {
    if (!changes_json) return false;
    if (!vfs_isready()) {
        printf("[DAEMONS] vfs not ready\n");
        return false;
    }
    NSData *jsonData = [NSData dataWithBytes:changes_json length:strlen(changes_json)];
    id changes = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
    if (![changes isKindOfClass:NSDictionary.class]) {
        printf("[DAEMONS] invalid change set\n");
        return false;
    }

    NSData *orig = nil;
    NSMutableDictionary *plist = nil;
    if (!cy_daemon_read_plist(&orig, &plist)) return false;

    int changed = 0;
    for (NSString *label in (NSDictionary *)changes) {
        if (![label isKindOfClass:NSString.class] || label.length == 0) continue;
        BOOL disable = [changes[label] boolValue];
        if (disable) {
            if (![plist[label] boolValue]) {
                plist[label] = @YES;
                changed++;
                printf("[DAEMONS] disabling %s\n", label.UTF8String);
            }
        } else {
            if (plist[label]) {
                [plist removeObjectForKey:label];
                changed++;
                printf("[DAEMONS] enabling %s\n", label.UTF8String);
            }
        }
    }

    NSData *out = nil;
    if (changed == 0) {
        out = orig;
    } else {
        out = [NSPropertyListSerialization dataWithPropertyList:plist
                                                         format:NSPropertyListXMLFormat_v1_0
                                                        options:0
                                                          error:nil];
        if (!out || out.length > orig.length) {
            out = [NSPropertyListSerialization dataWithPropertyList:plist
                                                             format:NSPropertyListBinaryFormat_v1_0
                                                            options:0
                                                              error:nil];
        }
    }
    if (!out || out.length > orig.length) {
        printf("[DAEMONS] plist too large %lu > %lu\n",
               (unsigned long)out.length, (unsigned long)orig.length);
        return false;
    }
    NSMutableData *padded = [NSMutableData dataWithData:out];
    while (padded.length < orig.length) [padded appendBytes:"\n" length:1];

    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"cy_daemons_%u.tmp", (unsigned)getpid()]];
    if (![padded writeToFile:tmp atomically:YES]) {
        printf("[DAEMONS] temp write failed\n");
        return false;
    }
    int r = vfs_overwritefile(kCyDaemonPlistPath, tmp.UTF8String);
    unlink(tmp.UTF8String);

    NSData *check = [NSData dataWithContentsOfFile:@(kCyDaemonPlistPath)];
    id parsed = check ? [NSPropertyListSerialization propertyListWithData:check options:0 format:nil error:nil] : nil;
    bool ok = (r == 0 && [parsed isKindOfClass:[NSDictionary class]]);
    printf("[DAEMONS] disabled.plist via vfs overwrite r=%d bytes=%lu changed=%d verify=%d\n",
           r, (unsigned long)padded.length, changed, ok ? 1 : 0);
    return ok;
}
