import Foundation
@testable import TrackFlowCore

enum Fixtures {
    /// Minimal Live 12 set: 1 MIDI track with an arrangement clip + EQ, 1 audio track with a session clip,
    /// 1 group track, 2 returns, a frozen track, 1 automation envelope, a limiter on the main track.
    static let smallSetXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <Ableton MajorVersion="5" MinorVersion="12.0_12402" Creator="Ableton Live 12.4.15b6">
      <LiveSet>
        <Tracks>
          <GroupTrack Id="1">
            <Name><EffectiveName Value="DRUMS" /></Name>
            <DeviceChain><DeviceChain><Devices /></DeviceChain></DeviceChain>
          </GroupTrack>
          <MidiTrack Id="2">
            <Name><EffectiveName Value="Bass" /><UserName Value="" /></Name>
            <Freeze Value="true" />
            <AutomationEnvelopes><Envelopes><AutomationEnvelope Id="0" /></Envelopes></AutomationEnvelopes>
            <DeviceChain>
              <MainSequencer>
                <ClipSlotList><ClipSlot Id="0"><ClipSlot><Value /></ClipSlot></ClipSlot></ClipSlotList>
                <ClipTimeable>
                  <ArrangerAutomation>
                    <Events>
                      <MidiClip Id="0" Time="0"><CurrentStart Value="0" /><CurrentEnd Value="64" /><Name Value="bass" /></MidiClip>
                      <MidiClip Id="1" Time="64"><CurrentStart Value="64" /><CurrentEnd Value="256" /><Name Value="bass2" /></MidiClip>
                    </Events>
                  </ArrangerAutomation>
                </ClipTimeable>
              </MainSequencer>
              <FreezeSequencer>
                <Sample><ArrangerAutomation><Events>
                  <AudioClip Id="9" Time="0"><CurrentStart Value="0" /><CurrentEnd Value="9999" /></AudioClip>
                </Events></ArrangerAutomation></Sample>
              </FreezeSequencer>
              <DeviceChain>
                <Devices>
                  <Eq8 Id="0"><UserName Value="" /></Eq8>
                  <PluginDevice Id="1">
                    <PluginDesc><Vst3PluginInfo Id="0"><Name Value="Pro-C 2" /></Vst3PluginInfo></PluginDesc>
                  </PluginDevice>
                </Devices>
              </DeviceChain>
            </DeviceChain>
          </MidiTrack>
          <AudioTrack Id="3">
            <Name><EffectiveName Value="Vox" /></Name>
            <DeviceChain>
              <MainSequencer>
                <ClipSlotList>
                  <ClipSlot Id="0"><ClipSlot><Value><AudioClip Id="0" Time="0"><CurrentEnd Value="16" /></AudioClip></Value></ClipSlot></ClipSlot>
                </ClipSlotList>
                <Sample><ArrangerAutomation><Events /></ArrangerAutomation></Sample>
              </MainSequencer>
              <DeviceChain><Devices><Saturator Id="0" /></Devices></DeviceChain>
            </DeviceChain>
          </AudioTrack>
          <ReturnTrack Id="4"><Name><EffectiveName Value="A-Reverb" /></Name>
            <DeviceChain><DeviceChain><Devices><Reverb Id="0" /></Devices></DeviceChain></DeviceChain>
          </ReturnTrack>
          <ReturnTrack Id="5"><Name><EffectiveName Value="B-Delay" /></Name>
            <DeviceChain><DeviceChain><Devices><Delay Id="0" /></Devices></DeviceChain></DeviceChain>
          </ReturnTrack>
        </Tracks>
        <MainTrack>
          <DeviceChain>
            <Mixer><Tempo><Manual Value="120" /></Tempo></Mixer>
            <DeviceChain><Devices><GlueCompressor Id="0" /><Limiter Id="1" /></Devices></DeviceChain>
          </DeviceChain>
        </MainTrack>
        <Scenes><Scene Id="0" /><Scene Id="1" /></Scenes>
        <Locators><Locators>
          <Locator Id="0"><Time Value="0" /><Name Value="Intro" /></Locator>
          <Locator Id="1"><Time Value="32" /><Name Value="Chorus" /></Locator>
        </Locators></Locators>
      </LiveSet>
    </Ableton>
    """

    static func gzip(_ text: String) throws -> Data {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let raw = dir.appendingPathComponent("set.xml")
        try Data(text.utf8).write(to: raw)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-k", raw.path]
        try p.run(); p.waitUntilExit()
        return try Data(contentsOf: raw.appendingPathExtension("gz"))
    }

    static func day(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Tokyo")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s.count == 10 ? s + " 12:00" : s)!
    }

    static var tokyo: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return c
    }
}
