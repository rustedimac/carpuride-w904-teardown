# Custom sound effects

Drop replacement WAVs here and `apply.sh` installs them into
`usr/share/minigui/res/audio/`. Match the stock format: **16000 Hz, mono, 16-bit PCM**
(apply.sh warns if not). Known names:

| File | Plays when |
| --- | --- |
| `startup.wav` | startup chime (~3 s) |
| `key.wav` | touch/key press |
| `double_beep.wav` | alert / event |
| `voice_respond.wav` | voice-command ack |
| `cit.wav` | factory-test tone |
| `shutdown.wav` | **not shipped by stock** — add one to get a shutdown sound |

`apply.sh <rootfs> revert` restores replaced originals and removes any added file.
