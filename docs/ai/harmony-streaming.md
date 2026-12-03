# HarmonyOS streaming

`simutil_harmony` exposes two `DeviceSession` implementations and the desktop
app shows both in the stream grid.

| Device | Session | Video | Rate |
| --- | --- | --- | --- |
| DevEco emulator | `HarmonyEmulatorSession` | RGBA frames from the emulator's POSIX shared-memory segment | display rate (~50–60 fps while the screen changes) |
| Phone / tablet | `HarmonyDeviceSession` | JPEG screenshots via `snapshot_display` + `hdc file recv` | about 1–2 fps (preview) |

Both inject input through `HarmonyDeviceService.tap` / `swipe` / `keyEvent` /
`inputText`, so a touch works the same in either stream. Sessions first call
`hdcKeyFor` so a DevEco instance name (`simutil_test`) becomes its hdc serial
(`127.0.0.1:5555`); that keeps input on the fast `uitest uiInput` path instead
of restarting the Emulator CLI for every touch.

Recording is not implemented; `startRecording` throws `UnsupportedError`.

## Emulator: `-streamOutput` shared memory

`HarmonyDeviceService.launchDevice` always passes `-streamOutput`. The
emulator then publishes the newest screen frame in a POSIX shared-memory
object named after its hdc port:

```
name = /emu-shm-frame-<hdc port>     e.g. /emu-shm-frame-5555
```

The object is 44 bytes of header followed by tightly packed RGBA8888 pixels,
top-down, no padding:

| Offset | Type | Meaning |
| --- | --- | --- |
| 0 | u32 | magic `HMFR` (`0x52464d48` little-endian) |
| 4 | u32 | ready flag, `1` when the frame is complete |
| 8 | u64 | frame counter; advances only when the screen changes |
| 16 | u64 | capture time, microseconds since the Unix epoch |
| 24 | u32 | width in pixels |
| 28 | u32 | height in pixels |
| 32 | u64 | reserved (0) |
| 40 | u32 | payload size = `width * height * 4` |
| 44 | bytes | RGBA8888 pixels |

macOS refuses an `mmap` longer than the shared object, and the object is only
slightly larger than one frame, so `SharedFrameSegment` maps a small prefix to
read the header and then remaps exactly `44 + payload`. A frame counter that
did not change since the last read is skipped; if it changed while copying,
the copy is discarded and retried on the next tick (16 ms).

`HarmonyEmulatorSession.frames(path: …)` scales each new frame with
nearest-neighbour sampling, drops alpha, and writes RGB888 into the file
behind a `SharedFrameTexture` (`simutil_h264`). No video codec is involved.
The view asks for a new size when the grid tile resizes, as
`EmulatorVideoView` does on Android.

An emulator started outside SimUtil (without `-streamOutput`) has no segment;
the session waits 30 seconds and then fails with a message asking for a
restart from SimUtil.

## Phones: screenshot polling

Huawei's own screen mirroring (`hosScrcpy`) speaks gRPC/H.264 over an abstract
socket created by an `uitest` extension library. The extension is not
reachable from a normal `hdc` shell session:

- `uitest start-daemon singleness --extension-name libscreen_casting.z.so …`
  either exits immediately or ignores the option, and the daemon never
  creates `scrcpy_grpc_socket`. This reproduces on both the phone and the
  emulator; the libraries in DevEco's `hosScrcpy` jar that contain the socket
  name do not match the md5 list the client uses for `uitest` 7.0.0.1.
- The upstream client uses `hdc fport tcp:<port> localabstract:scrcpy_grpc_socket`,
  then a plaintext HTTP/2 gRPC stream of `ScrcpyService.onStart`, whose
  `ReplyMessage.payload["data"].val_bytes` are H.264 access units. That part
  was confirmed from the client, but without the daemon socket there is no
  server to talk to.

Until the extension can be loaded, `HarmonyDeviceSession` polls
`snapshot_display -t jpeg -f <tmp>` and pulls the JPEG over `hdc file recv`
every 150 ms plus the round trip. It reports the real frame size parsed from
the JPEG and keeps going through transient capture failures (five in a row
end the session). The app decodes the JPEG with Flutter's image codec and
draws it as an image — a preview, not a video pipeline.

Next step for full-rate phone streaming: find the extension-loading contract
for `uitest 7.0.0.1` (library path or flag the daemon accepts), then feed the
gRPC H.264 stream into `H264Decoder`. None of DevEco's proprietary libraries
belong in this repository.