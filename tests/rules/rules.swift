// Reference translation of the integer rules in src/rules.blood.
@_cdecl("an_dark_ink")
public func ink(_ light: UInt64, _ previous: UInt64) -> UInt64 {
    if light >= 56 { return 1 }
    if light <= 44 { return 0 }
    return previous
}
@_cdecl("an_glass_tint")
public func tint(_ light: UInt64, _ ink: UInt64) -> UInt64 {
    if ink == 1 {
        if light >= 70 { return 0 }
        if light <= 50 { return 10 }
        return (71 - light) / 2
    }
    if light <= 22 { return 0 }
    if light >= 52 { return 10 }
    return (light - 21) / 3
}
@_cdecl("an_priority")
public func priority(_ k: UInt64) -> UInt64 {
    switch k { case 1: 80; case 2: 60; case 3: 50; case 4: 40; case 5: 30; default: 10 }
}
private func source(_ web: UInt64, _ system: UInt64, _ local: UInt64) -> UInt64 {
    if web > 1 && web >= system && web >= local { return 1 }
    if system > 1 && system >= local { return 2 }
    if local > 1 { return 3 }
    if web > 0 { return 1 }
    if system > 0 { return 2 }
    if local > 0 { return 3 }
    return 0
}
@_cdecl("an_panel_source")
public func panel(_ web: UInt64, _ system: UInt64, _ local: UInt64, _ detached: UInt64) -> UInt64 {
    if detached != 0 && (web > 1 || system > 1) { return source(web, system, 0) }
    return source(web, system, local)
}
private func band(_ p: UInt64) -> UInt64 { p <= 10 ? 0 : p <= 20 ? 1 : 2 }
@_cdecl("an_battery_event")
public func battery(_ prev: UInt64, _ now: UInt64, _ change: UInt64) -> UInt64 {
    if now > 100 || prev > 100 { return 0 }
    if change != 0 || (now == 100 && prev < 100) { return 1 }
    if band(now) < band(prev) { return 2 }
    return 0
}
@_cdecl("an_remaining")
public func remaining(_ deadline: UInt64, _ now: UInt64) -> UInt64 {
    deadline <= now ? 0 : deadline - now
}
@_cdecl("an_clip_allowed")
public func allowed(_ blocked: UInt64, _ length: UInt64, _ sensitive: UInt64) -> UInt64 {
    blocked == 0 && sensitive == 0 && length > 0 && length <= 32768 ? 1 : 0
}
@_cdecl("an_wave_step")
public func wave(_ history: UInt64, _ loss: UInt64) -> UInt64 {
    let a = loss >= 800 ? 0 : 800 - loss
    return (history % 4294967296) * 256 + (a * a * 100 + 639999) / 640000
}
