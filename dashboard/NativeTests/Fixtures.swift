import Foundation

// Scratch-only deterministic input, independent of the installed archive.
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let clock = ISO8601DateFormatter()
clock.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
for day in 1...8 {
  let charge = day > 4
  let start = Date(timeIntervalSince1970: 1704067200 + Double(day * 86400))
  let name = clock.string(from: start).replacingOccurrences(of: ":", with:"-") + "_0000000\(day).csv"
  let extra = charge ? ",input_w,adapter_w,eta_min,full" : ""
  var csv = "timestamp_utc,event,source,display,macos_pct,raw_pct,delta_pp,remaining_mah,raw_max_mah,design_mah,voltage_v,current_ma,instant_ma,power_w,temperature_c,external,charging,cycles,registry_unix,energy_wh,covered_s" + extra + ",battery_temp_c,battery_temp_max_c,cpu_temp_c,cpu_temp_max_c\n"
  for i in 0...120 {
    let t = start.addingTimeInterval(Double(i*60))
    let event = i == 0 ? (charge ? "charge":"start") : "sample"
    let percent = charge ? 38+i/2 : 100-i/2
    let watts = (charge ? -35 : 22) + i%9 + day
    let current = charge ? 2200 : -2000
    var row = [clock.string(from:t), event, charge ? "ac":"battery", "on", String(percent), String(percent-1), "1", String(percent*80), "8000", "8200", "12", String(current), String(current), String(watts), "33", charge ? "1":"0", charge ? "1":"0", "5", String(Int(t.timeIntervalSince1970)), String(Double(i)/3), String(i*60)]
    if charge { row += [String(49+i%7),"96",String(125-i),"0"] }
    row += [String(30+i/40),"34",String(48+i%18),"71"]
    csv += row.joined(separator:",") + "\n"
  }
  try Data(csv.utf8).write(to:folder.appendingPathComponent(name),options:.withoutOverwriting)
}
