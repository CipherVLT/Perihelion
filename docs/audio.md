# Headsets: Bluetooth and USB receivers

Perihelion uses PipeWire with WirePlumber, BlueZ for Bluetooth, and
Settings → Sound / Settings → Bluetooth in Perihelion Bar. Everything a
headset needs is installed and started for you at login; nothing to enable.

## Two different ways a wireless headset connects

| Mode | What the computer needs | Shows up as |
|---|---|---|
| **Receiver** (Logitech LIGHTSPEED, "2.4 GHz") | the headset's own USB receiver | a USB sound card, always, even with the headset off |
| **Bluetooth** | a Bluetooth adapter in the computer | a Bluetooth device you pair in Settings → Bluetooth |

A headset talks in **one mode at a time**. The USB receiver is *not* a
Bluetooth adapter: it only works with the headset in receiver mode, and a
headset in Bluetooth pairing mode cannot connect to it. Desktop PCs often have
no Bluetooth adapter at all; Settings → Bluetooth then says "No Bluetooth
adapter found". Plug in a USB Bluetooth adapter, or use the receiver.

With the receiver plugged in and the headset in Bluetooth mode (or off), the
receiver's sound card is still the output, so nothing is heard. That looks like
"the headset is connected but silent".

## Logitech G435

- **Receiver mode:** plug in the receiver, power the headset on. LED cyan =
  connected. Hold the **mute** button for 3 seconds to switch modes (cyan for
  5 s = receiver, blue for 5 s = Bluetooth).
- **Bluetooth mode:** hold **power + mute** for 3 seconds; the LED flashes blue
  while it waits to be paired. Pair it in Settings → Bluetooth (needs a
  Bluetooth adapter in the computer). It remembers one Bluetooth device at a
  time.

## Choosing where sound goes

Settings → Sound lists every output and input. The device you pick there is
remembered; a newly connected headset does not take over by itself, so pick it
once after connecting (or after switching modes). Bluetooth headsets offer a
music profile (A2DP, output only) and a call profile (HFP/HSP, output and
microphone, lower quality); choose the call profile when you need the
microphone.

## Checking what the computer sees

`perihelion-doctor` has an "Audio and Bluetooth" section: sound cards (USB
ones are marked), whether PipeWire and WirePlumber run, the current output and
input, and whether there is a Bluetooth adapter and it is on.
