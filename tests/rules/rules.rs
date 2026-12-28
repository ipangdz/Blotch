// Reference translation of the integer rules in src/rules.blood.
#[no_mangle]
pub extern "C" fn an_dark_ink(light: u64, previous: u64) -> u64 {
    if light >= 56 { 1 } else if light <= 44 { 0 } else { previous }
}
#[no_mangle]
pub extern "C" fn an_glass_tint(light: u64, ink: u64) -> u64 {
    if ink == 1 {
        if light >= 70 { return 0; }
        if light <= 50 { return 10; }
        return (71 - light) / 2;
    }
    if light <= 22 { return 0; }
    if light >= 52 { return 10; }
    (light - 21) / 3
}
#[no_mangle]
pub extern "C" fn an_priority(k: u64) -> u64 {
    match k { 1 => 80, 2 => 60, 3 => 50, 4 => 40, 5 => 30, _ => 10 }
}
fn source(web: u64, system: u64, local: u64) -> u64 {
    if web > 1 && web >= system && web >= local { return 1; }
    if system > 1 && system >= local { return 2; }
    if local > 1 { return 3; }
    if web > 0 { return 1; }
    if system > 0 { return 2; }
    if local > 0 { return 3; }
    0
}
#[no_mangle]
pub extern "C" fn an_panel_source(web: u64, system: u64, local: u64, detached: u64) -> u64 {
    if detached != 0 && (web > 1 || system > 1) { return source(web, system, 0); }
    source(web, system, local)
}
fn band(p: u64) -> u64 { if p <= 10 { 0 } else if p <= 20 { 1 } else { 2 } }
#[no_mangle]
pub extern "C" fn an_battery_event(prev: u64, now: u64, change: u64) -> u64 {
    if now > 100 || prev > 100 { return 0; }
    if change != 0 || (now == 100 && prev < 100) { return 1; }
    if band(now) < band(prev) { return 2; }
    0
}
#[no_mangle]
pub extern "C" fn an_remaining(deadline: u64, now: u64) -> u64 { deadline.saturating_sub(now) }
#[no_mangle]
pub extern "C" fn an_clip_allowed(blocked: u64, length: u64, sensitive: u64) -> u64 {
    (blocked == 0 && sensitive == 0 && length > 0 && length <= 32768) as u64
}
#[no_mangle]
pub extern "C" fn an_wave_step(history: u64, loss: u64) -> u64 {
    let a = 800u64.saturating_sub(loss);
    (history % 4294967296) * 256 + (a * a * 100 + 639999) / 640000
}
