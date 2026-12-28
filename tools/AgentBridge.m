#import "../src/AgentWire.h"
#import <signal.h>

#ifndef BLOTCH_VERSION
#define BLOTCH_VERSION "dev"
#endif

// This process has no shell or tool execution path. A missing decision means
// the host must continue its own approval flow.
static void emit(NSDictionary *value) {
    NSData *body = AgentPacket(value);
    fwrite(body.bytes, 1, body.length, stdout);
    fflush(stdout);
}
static NSDictionary *ask(NSDictionary *input, int testPID) {
    struct sockaddr_un address;
    if (!AgentAddress(&address, testPID))
        return nil;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return nil;
    NSData *packet = AgentPacket(input);
    NSDictionary *answer = nil;
    if (packet.length < 32768 && connect(fd, (void *)&address, sizeof(address)) == 0 &&
        AgentPeer(fd, @"Blotch") && write(fd, packet.bytes, packet.length) == (ssize_t)packet.length) {
        struct timeval tv = {110, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        char buf[32768];
        size_t n = 0;
        ssize_t bytes;
        while (n < sizeof(buf) && (bytes = read(fd, buf + n, sizeof(buf) - n)) > 0) {
            n += bytes;
            if (buf[n - 1] == '\n')
                break;
        }
        if (n > 0 && buf[n - 1] == '\n') {
            id obj = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buf length:n]
                                                     options:0
                                                       error:nil];
            if ([obj isKindOfClass:NSDictionary.class])
                answer = obj;
        }
    }
    close(fd);
    return answer;
}
static BOOL sensitive(NSString *text) {
    return [text rangeOfString:@"password|passphrase|secret|token|api[-_ ]?key|authorization|private "
                               @"key|bearer |one[- ]time code|[\\x{202a}-\\x{202e}\\x{2066}-\\x{2069}]"
                       options:NSRegularExpressionSearch | NSCaseInsensitiveSearch]
               .location != NSNotFound;
}
static NSDictionary *hook(NSDictionary *input, NSString *client, int testPID) {
    NSString *event = AgentString(input[@"hook_event_name"]);
    NSString *sid = AgentString(input[@"session_id"]);
    if ([client isEqual:@"Antigravity"]) {
        event = AgentString(input[@"hookEventName"]);
        sid = AgentString(input[@"conversationId"]);
        if ([event isEqual:@"PreInvocation"])
            event = @"UserPromptSubmit";
        else if (![event isEqual:@"Stop"])
            return @{};
    }
    if ([client isEqual:@"Grok Build"]) {
        // Grok CLI also supplies names for compatible hook formats.
        // Only accept lifecycle events, never turn a tool event into an approval.
        if (!event.length)
            event = AgentString(input[@"hookEventName"]);
        if (!sid.length)
            sid = AgentString(input[@"sessionId"]);
        if ([event isEqual:@"StopFailure"])
            event = @"Interrupt";
        if (![(@[ @"UserPromptSubmit", @"Stop", @"SessionEnd", @"Interrupt" ]) containsObject:event])
            return @{};
    }
    if (![(@[ @"PermissionRequest", @"UserPromptSubmit", @"Stop", @"SessionEnd",
              @"Interrupt" ]) containsObject:event] ||
        !sid.length || sid.length > 256)
        return @{};
    NSMutableDictionary *message = [@{
        @"client" : client,
        @"session" : sid,
        @"event" : event,
        @"project" : AgentString(input[@"cwd"]).lastPathComponent ?: @""
    } mutableCopy];
    if ([event isEqual:@"PermissionRequest"]) {
        NSString *tool = AgentString(input[@"tool_name"]);
        if (!tool.length || ![input[@"tool_input"] isKindOfClass:NSDictionary.class] ||
            [tool isEqual:@"AskUserQuestion"])
            return @{};
        NSData *payload =
            [NSJSONSerialization dataWithJSONObject:input[@"tool_input"]
                                            options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                              error:nil];
        NSString *detail = [[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
        if (!detail.length || detail.length > 6000 || sensitive(detail) || sensitive(tool) ||
            sensitive(AgentString(input[@"cwd"])))
            return @{};
        NSDictionary *fields = input[@"tool_input"];
        if ([tool isEqual:@"Bash"] && AgentString(fields[@"command"]).length &&
            (fields.count == 1 || (fields.count == 2 && AgentString(fields[@"description"]).length))) {
            detail = fields[@"command"];
            if (fields[@"description"])
                detail = [NSString stringWithFormat:@"%@\n%@", detail, fields[@"description"]];
        }
        message[@"question"] = [NSString stringWithFormat:@"Allow %@?", tool];
        message[@"detail"] = [NSString stringWithFormat:@"%@\n\n%@", detail, AgentString(input[@"cwd"])];
    }
    NSDictionary *reply = ask(message, testPID);
    if (![event isEqual:@"PermissionRequest"] ||
        ![@[ @"deny", @"allow" ] containsObject:AgentString(reply[@"decision"])])
        return @{};
    return @{
        @"hookSpecificOutput" : @{@"hookEventName" : event, @"decision" : @{@"behavior" : reply[@"decision"]}}
    };
}
static NSDictionary *mcp(NSDictionary *request, NSString *client, int testPID) {
    id rid = request[@"id"];
    if (!rid)
        return nil;
    NSString *method = AgentString(request[@"method"]);
    NSDictionary *params = [request[@"params"] isKindOfClass:NSDictionary.class] ? request[@"params"] : @{};
    NSDictionary *result;
    if ([method isEqual:@"initialize"]) {
        NSString *version = AgentString(params[@"protocolVersion"]);
        if (![@[ @"2024-11-05", @"2025-03-26", @"2025-06-18", @"2025-11-25" ] containsObject:version])
            version = @"2025-11-25";
        result = @{
            @"protocolVersion" : version,
            @"serverInfo" : @{@"name" : @"blotch", @"version" : @BLOTCH_VERSION},
            @"capabilities" : @{@"tools" : @{}}
        };
    } else if ([method isEqual:@"ping"])
        result = @{};
    else if ([method isEqual:@"tools/list"]) {
        result = @{
            @"tools" : @[ @{
                @"name" : @"ask_user",
                @"description" :
                    @"Ask a short question on this Mac. Never request credentials or use for tool approvals.",
                @"inputSchema" : @{
                    @"type" : @"object",
                    @"required" : @[ @"question" ],
                    @"properties" : @{
                        @"question" : @{@"type" : @"string", @"maxLength" : @1000},
                        @"options" : @{
                            @"type" : @"array",
                            @"maxItems" : @8,
                            @"items" : @{@"type" : @"string", @"maxLength" : @120}
                        }
                    }
                }
            } ]
        };
    } else if ([method isEqual:@"tools/call"] && [params[@"name"] isEqual:@"ask_user"]) {
        NSDictionary *args =
            [params[@"arguments"] isKindOfClass:NSDictionary.class] ? params[@"arguments"] : @{};
        NSString *prompt = AgentString(args[@"question"]);
        id options = args[@"options"] ?: @[];
        BOOL ok = prompt.length > 0 && prompt.length <= 1000 && !sensitive(prompt) &&
                  [options isKindOfClass:NSArray.class] && [options count] <= 8;
        if (ok)
            for (id item in options)
                if (!AgentString(item).length || AgentString(item).length > 120 || sensitive(AgentString(item)))
                    ok = NO;
        NSString *value =
            ok ? AgentString(ask(
                     @{@"event" : @"Question", @"client" : client, @"question" : prompt, @"options" : options},
                     testPID)[@"text"])
               : @"";
        result = @{
            @"isError" : value.length ? @NO : @YES,
            @"content" : @[ @{
                @"type" : @"text",
                @"text" : value.length ? value : @"No answer. Check Blotch or ask in the host."
            } ]
        };
    } else
        return @{
            @"jsonrpc" : @"2.0",
            @"id" : rid,
            @"error" : @{@"code" : @(-32601), @"message" : @"Unknown method"}
        };
    return @{@"jsonrpc" : @"2.0", @"id" : rid, @"result" : result};
}
int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 3)
            return 2;
        signal(SIGPIPE, SIG_IGN);
        NSString *mode = @(argv[1]), *client = @(argv[2]);
        // Test clients run under the CLI process, not under the probe itself.
        // Never route an invalid test address to the user's listener.
        int testPID = 0;
        if (argc == 4 && !strcmp(argv[3], "--self-test"))
            testPID = getppid();
        else if (argc == 4 && !strncmp(argv[3], "--test-pid=", 11)) {
            char *end;
            long pid = strtol(argv[3] + 11, &end, 10);
            if (*end || pid < 2 || pid > INT_MAX)
                return 2;
            testPID = (int)pid;
        } else if (argc != 3)
            return 2;
        if (![(@[ @"Codex", @"Claude Code", @"Grok Build", @"Antigravity", @"MCP" ]) containsObject:client])
            return 2;
        if ([mode isEqual:@"hook"]) {
            // Hook hosts send one JSON object, sometimes indented. Read complete
            // lines up to the packet limit, allowing the host to keep stdin open.
            char buf[65538];
            size_t total = 0;
            id d = nil;
            while (total < 65536 && fgets(buf + total, (int)(sizeof(buf) - total), stdin)) {
                total += strlen(buf + total);
                if (total > 65536)
                    break;
                if (total && (buf[total - 1] == '\n' || feof(stdin))) {
                    NSData *data = [NSData dataWithBytesNoCopy:buf length:total freeWhenDone:NO];
                    d = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                    if (d)
                        break;
                }
            }
            emit([d isKindOfClass:NSDictionary.class] ? hook(d, client, testPID) : @{});
            return 0;
        }
        if (![mode isEqual:@"mcp"])
            return 2;
        char buf[65536];
        while (fgets(buf, sizeof(buf), stdin))
            @autoreleasepool {
                if (!strchr(buf, '\n') && !feof(stdin))
                    return 1;
                id d = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buf length:strlen(buf)]
                                                       options:0
                                                         error:nil];
                if (![d isKindOfClass:NSDictionary.class])
                    continue;
                NSDictionary *reply = mcp(d, client, testPID);
                if (reply)
                    emit(reply);
            }
    }
    return 0;
}
