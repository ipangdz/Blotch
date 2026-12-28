#import "Native.h"
#import "AgentWire.h"
#import <fcntl.h>

// A hook owns a single short-lived socket until the user responds. Only
// metadata about running clients is kept, never a transcript or tool history.
static dispatch_source_t listener;
static NSMutableDictionary<NSString *, NSDictionary *> *pending, *running;
static NSMutableDictionary<NSString *, dispatch_source_t> *clients;
static NSString *socketPath;
static BOOL IsBridgeTest(void) {
    return A.testing && [NSProcessInfo.processInfo.arguments containsObject:@"--bridge-check"];
}
static void UpdateAgents(void) {
    NSMutableArray *rows = [NSMutableArray array];
    NSMutableSet *waiting = [NSMutableSet set];
    for (NSDictionary *request in pending.allValues) {
        [rows addObject:request[@"row"]];
        [waiting addObject:request[@"session"]];
    }
    for (NSString *key in running)
        if (![waiting containsObject:key])
            [rows addObject:running[key]];
    A.data[@"agents"] = [rows sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"date"] compare:a[@"date"]];
    }];
    A.data[@"working"] = @(rows.count - pending.count);
    A.data[@"asks"] = @(pending.count);
    [A advanceNotices];
    for (ANPane *p in A.panes.copy) {
        if (![p.state[@"expanded"] boolValue])
            continue;
        if ([p.state[@"page"] isEqual:@"conversation"] && !pending[p.state[@"agent"] ?: @""]) {
            [p.window makeFirstResponder:nil];
            [p.fields removeObjectForKey:@"send"];
            [p.state removeObjectsForKeys:@[ @"question", @"agent", @"selected", @"detail" ]];
            p.state[@"page"] = @"work";
        }
        if ([p.state[@"page"] isEqual:@"work"])
            [p render];
    }
}
static void Complete(NSString *key, NSDictionary *response) {
    dispatch_source_t source = clients[key];
    if (!source)
        return;
    [clients removeObjectForKey:key];
    int fd = (int)dispatch_source_get_handle(source);
    NSData *packet = AgentPacket(response);
    // The hook requires a complete newline-terminated JSON answer. A closed
    // client or partial delivery must always leave the decision with the host.
    send(fd, packet.bytes, packet.length, MSG_DONTWAIT);
    dispatch_source_cancel(source);
    if (!pending[key])
        return;
    [pending removeObjectForKey:key];
    for (NSDictionary *n in A.notices.copy)
        if ([key isEqual:n[@"noticeSession"]])
            [A.notices removeObject:n];
    UpdateAgents();
}
static void Incoming(NSString *key, NSDictionary *d) {
    NSString *event = AgentString(d[@"event"]), *runner = AgentString(d[@"client"]);
    NSString *project = AgentString(d[@"project"]);
    NSString *sid = Format(@"%@/%@", runner, AgentString(d[@"session"]));
    BOOL permission = [event isEqual:@"PermissionRequest"];
    if (!runner.length || A.locked || !On(@"agentOptIn")) {
        Complete(key, @{});
        return;
    }
    if (!permission && ![event isEqual:@"Question"]) {
        if ([event isEqual:@"UserPromptSubmit"]) {
            NSDictionary *row = @{
                @"id" : sid,
                @"runner" : runner,
                @"project" : project,
                @"date" : NSDate.date,
                @"title" : @"Working",
                @"processState" : @"alive",
                @"activity" : @"working"
            };
            running[sid] = row;
            Later(3600, ^{
                if (running[sid] == row) {
                    [running removeObjectForKey:sid];
                    UpdateAgents();
                }
            });
        } else {
            BOOL hadTurn = running[sid] != nil;
            [running removeObjectForKey:sid];
            if (hadTurn && [event isEqual:@"Stop"] && On(@"finished"))
                [A notice:4
                      head:runner
                      body:Format(@"%@ finished", runner)
                    symbol:@"checkmark.circle.fill"
                      page:@"work"
                     agent:@""];
        }
        Complete(key, @{});
        UpdateAgents();
        return;
    }
    if (!On(@"decisions") || !AgentString(d[@"question"]).length) {
        Complete(key, @{});
        return;
    }
    NSMutableArray *options = [NSMutableArray array];
    if (permission) {
        [options addObject:@{@"label" : @"Allow once", @"key" : @"allow"}];
        [options addObject:@{@"label" : @"Deny", @"key" : @"deny"}];
        [options addObject:@{@"label" : @"Decide in agent", @"key" : @"pass"}];
    } else if ([d[@"options"] isKindOfClass:NSArray.class]) {
        for (id label in d[@"options"])
            if (AgentString(label).length)
                [options addObject:@{@"label" : label, @"key" : @(options.count + 1).stringValue}];
    }
    NSDictionary *question = @{
        @"stamp" : key,
        @"question" : d[@"question"],
        @"options" : options,
        @"permission" : @(permission),
        @"detail" : AgentString(d[@"detail"])
    };
    NSDictionary *row = @{
        @"id" : key,
        @"runner" : runner,
        @"project" : project,
        @"date" : NSDate.date,
        @"title" : permission ? @"Permission request" : @"Question",
        @"processState" : @"alive",
        @"activity" : @"needs_input"
    };
    pending[key] = @{@"row" : row, @"question" : question, @"session" : sid};
    [A notice:1
          head:runner
          body:Format(@"%@ · %@", runner, row[@"title"])
        symbol:@"hand.raised.fill"
          page:@"work"
         agent:key];
    UpdateAgents();
}
static void Listen(int sock) {
    int fd = accept(sock, NULL, NULL);
    if (fd < 0)
        return;
    if (!AgentPeer(fd, @"BlotchAgent") || clients.count >= 24) {
        close(fd);
        return;
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    NSString *key = NSUUID.UUID.UUIDString;
    dispatch_source_t source =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    clients[key] = source;
    NSMutableData *packet = [NSMutableData data];
    dispatch_source_set_event_handler(source, ^{
        if (!clients[key])
            return;
        char bytes[4096];
        ssize_t n = recv(fd, bytes, sizeof(bytes), MSG_DONTWAIT);
        if (n < 0 && (errno == EAGAIN || errno == EINTR))
            return;
        if (n <= 0 || packet.length + n > 32768 || pending[key]) {
            Complete(key, @{});
            return;
        }
        [packet appendBytes:bytes length:(NSUInteger)n];
        if (bytes[n - 1] != '\n')
            return;
        id request = [NSJSONSerialization JSONObjectWithData:packet options:0 error:nil];
        if ([request isKindOfClass:NSDictionary.class])
            Incoming(key, request);
        else
            Complete(key, @{});
    });
    dispatch_source_set_cancel_handler(source, ^{
        close(fd);
    });
    dispatch_resume(source);
    Later(105, ^{
        Complete(key, @{});
    });
}
void CancelPendingDecisions(void) {
    for (NSString *key in pending.allKeys)
        Complete(key, @{});
}
void WorkConnect(void) {
    if (A.testing && !IsBridgeTest())
        return;
    if (listener) {
        dispatch_source_cancel(listener);
        listener = nil;
        unlink(socketPath.fileSystemRepresentation);
    }
    for (NSString *key in clients.allKeys)
        Complete(key, @{});
    for (NSDictionary *n in A.notices.copy)
        if ([n[@"noticePage"] isEqual:@"work"])
            [A.notices removeObject:n];
    clients = [NSMutableDictionary dictionary];
    running = [NSMutableDictionary dictionary];
    pending = [NSMutableDictionary dictionary];
    A.data[@"connected"] = @NO;
    UpdateAgents();
    if (!On(@"agentOptIn") || A.locked)
        return;
    struct sockaddr_un address;
    if (!AgentAddress(&address, IsBridgeTest() ? getpid() : 0))
        return;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    fcntl(fd, F_SETFL, O_NONBLOCK);
    socketPath = @(address.sun_path);
    if (bind(fd, (void *)&address, sizeof(address))) {
        if (errno != EADDRINUSE || connect(fd, (void *)&address, sizeof(address)) == 0 ||
            errno != ECONNREFUSED || unlink(address.sun_path) || bind(fd, (void *)&address, sizeof(address))) {
            close(fd);
            return;
        }
    }
    if (listen(fd, 8)) {
        close(fd);
        return;
    }
    listener = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(listener, ^{
        Listen(fd);
    });
    dispatch_source_set_cancel_handler(listener, ^{
        close(fd);
    });
    dispatch_resume(listener);
    A.data[@"connected"] = @YES;
}

static NSDictionary *Question(NSString *key) {
    if (!A.demo || IsBridgeTest())
        return pending[key];
    for (NSDictionary *row in A.data[@"agents"]) {
        if (![row[@"id"] isEqual:key])
            continue;
        NSDictionary *q = [key isEqual:@"sample-a"]
                              ? A.data[@"fixtureQuestion"]
                              : @{@"stamp" : key, @"question" : @"What should I review next?"};
        return @{@"row" : row, @"question" : q};
    }
    return nil;
}
static void CopySetup(ANPane *pane, NSString *selection) {
    NSArray *parts = [selection componentsSeparatedByString:@":"];
    NSDictionary *commands = @{
        @"Codex": @"codex mcp add blotch --",
        @"Claude Code": @"claude mcp add --scope user blotch --",
        @"Grok Build": @"grok mcp add --scope user blotch --",
        @"Antigravity": @"agy mcp add blotch"
    };
    NSDictionary *paths = @{
        @"Codex": @"~/.codex/hooks.json",
        @"Claude Code": @"~/.claude/settings.json",
        @"Grok Build": @"~/.grok/hooks/blotch.json",
        @"Antigravity": @"~/.gemini/config/hooks.json"
    };
    NSString *runner = parts.lastObject;
    if (parts.count != 2 || !commands[runner])
        return;
    NSString *exe = [NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"BlotchAgent"];
    NSString *quoted = [exe stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
    NSString *text, *note;
    if ([parts.firstObject isEqual:@"ask"]) {
        text = Format(@"%@ '%@' mcp '%@'", commands[runner], quoted, runner);
        note = Format(@"Command copied. Run it in Terminal, then reopen %@.", runner);
    } else if ([parts.firstObject isEqual:@"hook"]) {
        BOOL agy = [runner isEqual:@"Antigravity"];
        BOOL grok = [runner isEqual:@"Grok Build"];
        NSArray *events = agy ? @[ @"PreInvocation", @"Stop" ]
                        : grok ? @[ @"UserPromptSubmit", @"Stop", @"StopFailure", @"SessionEnd" ]
                               : @[ @"UserPromptSubmit", @"PermissionRequest", @"Stop", @"SessionEnd" ];
        NSMutableDictionary *hooks = [NSMutableDictionary dictionary];
        for (NSString *event in events) {
            NSDictionary *handler = @{
                @"type": @"command",
                @"command": Format(@"'%@' hook '%@'", quoted, runner),
                @"timeout": [event isEqual:@"PermissionRequest"] ? @120 : @5
            };
            hooks[event] = agy ? @[ handler ] : @[ @{@"hooks": @[ handler ]} ];
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:@{ (agy ? @"blotch" : @"hooks"): hooks }
            options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes
            error:nil];
        text = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
        note = Format(@"Setup copied. Merge into %@.", paths[runner]);
    } else
        return;
    if (A.testing)
        pane.state[@"testSetup"] = text;
    else {
        [NSPasteboard.generalPasteboard clearContents];
        if (![NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString])
            note = @"Couldn’t copy. Try again.";
    }
    pane.state[@"setupNote"] = note;
    [pane render];
}
BOOL WorkAction(ANPane *p, NSString *op, NSString *data) {
    if ([op isEqual:@"agentHelp"]) {
        NSURL *url = [NSBundle.mainBundle URLForResource:@"Agents" withExtension:@"txt"];
        if (url)
            [NSWorkspace.sharedWorkspace openURL:url];
    } else if ([op isEqual:@"copySetup"]) {
        CopySetup(p, data);
    } else if ([op isEqual:@"inspect"] || [op isEqual:@"inspectAgain"]) {
        NSString *key = p.state[@"agent"] ?: @"";
        NSDictionary *request = Question(key);
        [p.fields removeObjectForKey:@"send"];
        if (!request) {
            [p act:@"page:work"];
            return YES;
        }
        p.state[@"selected"] = request[@"row"];
        p.state[@"question"] = request[@"question"];
        [p render];
    } else if ([op isEqual:@"answer"] || [op isEqual:@"reply"]) {
        NSString *key = p.state[@"agent"] ?: @"";
        NSDictionary *q = Question(key)[@"question"];
        if (!q || ![q[@"stamp"] isEqual:p.state[@"question"][@"stamp"]] || p.state[@"question"][@"key"] ||
            !data.length || data.length > 4000)
            return YES;
        NSDictionary *response = nil;
        if ([op isEqual:@"answer"]) {
            for (NSDictionary *option in q[@"options"])
                if ([data isEqual:option[@"key"]])
                    response =
                        [q[@"permission"] boolValue] ? @{@"decision" : data} : @{@"text" : option[@"label"]};
        } else if (![q[@"permission"] boolValue])
            response = @{@"text" : data};
        if (!response)
            return YES;
        if (A.demo && !IsBridgeTest())
            A.data[@"testPayload"] = @{@"stamp" : q[@"stamp"], @"choice" : data};
        else
            Complete(key, response);
    } else
        return NO;
    return YES;
}
