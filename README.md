# SPFKAudioHardware

[![Version](https://img.shields.io/github/v/tag/ryanfrancesconi/spfk-audio-hardware)](https://github.com/ryanfrancesconi/spfk-audio-hardware/tags)
[![Swift](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-audio-hardware%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/ryanfrancesconi/spfk-audio-hardware)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Fryanfrancesconi%2Fspfk-audio-hardware%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/ryanfrancesconi/spfk-audio-hardware)

Swift access to the Core Audio Hardware Abstraction Layer on macOS: audio devices, their
properties, and property-change notifications. Devices are `Sendable` and the manager is an actor,
with `async` reads and writes.

## Features

- List all devices, or filter by input, output, aggregate, Bluetooth, or matched input/output pairs
- Get and set the default input, output and system output devices
- List the devices another process is using
- Read a device from its ID without `async`, for a Core Audio callback (`AudioDeviceReference`)
- Read and write device properties: name, UID, transport type, sample rate, volume (scalar and dB),
  balance, mute, channel counts and names, stream formats, latency, safety offset, buffer size,
  clock source and domain, hog mode
- Change sample rate and wait for the device to confirm it (`SampleRateState`)
- Create and remove aggregate devices
- Hardware, device and stream property changes posted to `NotificationCenter` as
  `AudioHardwareNotification`, `AudioDeviceNotification` and `AudioStreamNotification`
- A direct callback for default output changes, for a response that cannot wait for the main actor

## Usage

```swift
let hardware = AudioHardwareManager.shared
try await hardware.start()

let outputs = try await hardware.outputDevices()
let device = await hardware.defaultOutputDevice
try await device?.sampleRateUpdater.updateAndWait(sampleRate: 48000)
```

```swift
for await note in NotificationCenter.default.notifications(named: .deviceListChanged) {
    guard case let .deviceListChanged(_, event) = note.object as? AudioHardwareNotification else { continue }
    print(event.addedDevices, event.removedDevices)
}
```

```swift
// Called on Core Audio's thread, until the observation is cancelled or released.
let observation = try hardware.observeDefaultOutputDevice {
    // Return quickly; hand slow work to another thread.
}
```

## Concurrency

Swift 6 language mode with strict concurrency checking. `AudioHardwareManager`, `AudioObjectPool`
and each device's `SampleRateState` are actors. `AudioDevice` is a `Sendable` class whose property
getters and setters are synchronous HAL calls with no actor hop; lookups and device lists are
`async`. `updateAndWait(sampleRate:)` cancels a change already waiting and throws if the device
does not have the new rate by a timeout. Some devices take the rate long before Core Audio announces
it, so at the timeout the device itself is asked.

## Testing against a device

`SPFKAudioHardwareTesting` is a library for test targets. It picks an output that doesn't depend on what
the Mac is set to: Apple's Null Audio Device, which is silent, or a built-in output where that driver isn't
installed. A build of the driver is in `Tests/Extras`.

## Relation to CoreAudio's Swift API

Since macOS 15, CoreAudio's Swift overlay has its own object model of the HAL: the `AudioHardware*`
classes, from the system object down to devices, streams, controls and process taps. They mirror HAL
objects and their properties one for one, with throwing getters and setters. This package predates
them: it derives from SimplyCoreAudio, begun in 2014, and was written against the C API because there
was no Swift one. It is a layer above that mirror: it confirms sample-rate changes, delivers typed
notifications and device-list differences, and names channels.

## Notes

- Call `start()` before use. Nothing is observed until it has been called; calling it again is harmless.
- The manager's device list is a cache updated from HAL notifications and can lag the hardware.
  `AudioDevice.lookup(uid:)` queries the HAL directly.
- `setNominalSampleRate` returns before the rate has changed. Use `sampleRateUpdater` to wait for it.
- Notifications are posted on the main actor, so a busy main thread delays them.
  `observeDefaultOutputDevice(_:)` is not delayed by it.

## License

MIT. Derived from [SimplyCoreAudio](https://github.com/rnine/SimplyCoreAudio) by Ruben Nine.

## About

[Spongefork](https://spongefork.com) is a small software studio in Portland, Oregon. Founded in [1999](https://spongefork.com/history/) by musician and developer [Ryan Francesconi](https://ryanfrancesconi.com/), Spongefork began as a live audio improvisation instrument of the same name. From 2026, it returns as a home for media tools and experiments for anyone curating collections of sound, photos or video. Alongside the apps, Spongefork shares open source components on [GitHub](https://github.com/ryanfrancesconi).
