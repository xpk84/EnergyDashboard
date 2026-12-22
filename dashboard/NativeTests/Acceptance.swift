import AppKit

@main struct NativeAcceptance {
  @MainActor static func main() {
    L10n.language = "ru"
    NSApplication.shared.setActivationPolicy(.accessory)
    DispatchQueue.main.async {
      Task { @MainActor in
        do { try await exercise(); exit(0) }
        catch { print(error); exit(1) }
      }
    }
    NSApp.run()
  }
  @MainActor static func exercise() async throws {
    NSApplication.shared.setActivationPolicy(.accessory)

    let suite = "ed.acceptance.\(UUID().uuidString)"
    let prefs = UserDefaults(suiteName:suite)!
    defer { prefs.removePersistentDomain(forName:suite) }
    let monitor = Dashboard(
      preferences: DashboardPreferences(defaults:prefs), terminationHandler: {})
    monitor.install()
    autoreleasepool { monitor.show() }
    monitor.liveFeed?.stop()
    weak var win: NSWindow?
    win = monitor.window
    weak var owner: DashboardView?
    owner = monitor.page
    func memory(_ mode:String) {
      print(mode,Double(ApplicationMemorySampler.physicalFootprint()) / 1048576)
      fflush(stdout)
    }
    let full = CommandLine.arguments.contains("--full")
    let visual = CommandLine.arguments.contains("--visual")
    let count = full ? 8640 : 360
    for start in stride(from:0,to:count,by:256) {
      autoreleasepool {
        var batch = LiveFixture.batch(start:start,count:min(256,count-start))
        batch.agentVersion = "2.3"
        owner!.receive(batch)
      }
    }
    try await Task.sleep(nanoseconds: 300_000_000)
    for width in visual ? [900,1090,1140] : [1140] {
      win!.setContentSize(NSSize(width:width,height:width == 900 ? 568:872))
      for tab in visual ? [0,1,2,3] : [2] {
        let v = owner!
        v.tabs.selectedSegment = min(2,tab); v.switchTab()
        if tab>=2 {
          let modes = v.balance.subviews.compactMap { $0 as? NSButton }
          modes[tab-2].performClick(nil)
          guard v.balance.selectedSegment == tab-2 else {print("FAIL balance click");exit(1)}
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        v.layoutSubtreeIfNeeded()
        let plot = tab == 2 ? v.live.charts : v.archive.charts
        print(width, tab, plot.frame,plot.times.count)
        if tab == 0 || tab == 1 {
          let frame = plot.frame
          guard frame.minX == 12, frame.minY == 110,
                frame.maxY == v.archive.bounds.height - 8,
                v.archive.subviews.contains(where: { panel in
                  !panel.isHidden && panel.frame.minY == frame.minY && panel.frame.height == frame.height &&
                    abs(panel.frame.minX - frame.maxX - 12) < 0.01 &&
                    abs(v.archive.bounds.width - panel.frame.maxX - 12) < 0.01 &&
                    panel.layer?.cornerRadius == 6
                }) else { print("FAIL archive margins", width, tab, frame); exit(1) }
        }
        guard !plot.isHiddenOrHasHiddenAncestor, plot.times.count == (tab == 2 ? count:121) else {print("FAIL plot state");exit(1)}
        if visual {
          guard v.settings.frame.maxX < v.bounds.width, v.versions.frame.minX > v.memory.frame.maxX,
            v.hitTest(v.convert(NSPoint(x:v.settings.frame.midX,y:v.settings.frame.midY),to:v.superview)) === v.settings
          else {print("FAIL toolbar");exit(1)}
          if tab == 2 {
            let table = v.live.processTable
            let header = table.headerView!
            for i in [1,2] {
              let rect = header.headerRect(ofColumn:i)
              let point = header.convert(NSPoint(x:rect.midX,y:rect.midY),to:nil)
              guard win!.contentView?.hitTest(win!.contentView!.superview!.convert(point,from:nil)) === header,
                rect.width >= (i == 1 ? 76 : 96) else {print("FAIL clickable full header",i,rect);exit(1)}
            }
            for (i,ascending) in [(2,false),(2,true),(1,false),(1,true),(1,false)] {
              let rect = header.headerRect(ofColumn:i)
              let point = header.convert(NSPoint(x:rect.midX,y:rect.midY),to:nil)
              func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:win!.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
              }
              NSApp.postEvent(event(.leftMouseUp),atStart:true)
              header.mouseDown(with:event(.leftMouseDown))
              try await Task.sleep(nanoseconds: 50_000_000)
              guard table.sortDescriptors.first?.ascending == ascending, table.sortDescriptors.first?.key == table.tableColumns[i].identifier.rawValue else {print("FAIL header click",i,ascending,table.sortDescriptors);exit(1)}
              if i == 2 && table.sortDescriptors.first?.ascending == false {
                let image = v.bitmapImageRepForCachingDisplay(in:v.bounds)!
                v.cacheDisplay(in:v.bounds,to:image)
                try image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"ram-\(width).png"))
              }
            }
          }
          let rep = v.bitmapImageRepForCachingDisplay(in:v.bounds)!
          v.cacheDisplay(in:v.bounds,to:rep)
          try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"view-\(width)-\(tab).png"))
        }
      }
    }
    memory("TRANSITION")
    try await Task.sleep(nanoseconds: 3_000_000_000)
    memory("OPEN")
    if full {
      let v = owner!
      v.live.charts.togglePin(index: 4320)
      v.live.charts.zoom(by: 2)
      let pinned = v.live.selectedSequence
      for i in 0..<120 {
        v.receive(LiveFixture.batch(start:count+i,count:1))
        try await Task.sleep(nanoseconds: 100_000_000)
        guard v.live.selectedSequence == pinned, v.live.charts.degree > 1.9 else {print("FAIL rolling day loses pin or zoom",i);exit(1)}
      }
      memory("ROLLING")
    }
    autoreleasepool { win!.close() }
    try await Task.sleep(nanoseconds: 5_000_000_000)
    guard owner == nil else {print("FAIL retained view");exit(1)}
    guard win == nil else {print("FAIL retained window");exit(1)}
    memory("CLOSED")
  }
}
