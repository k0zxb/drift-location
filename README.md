# Drift

Simulates your iPhone's location from the phone itself: teleport, follow a route on real paths and roads, or steer with a joystick. Needs iOS 17.4 or later.

It uses the same developer location service as Xcode. A loopback tunnel lets the app reach that service on the phone it runs on. The free WireGuard app provides one end and Drift the other, because Apple removed LocalDevVPN from the App Store in December 2026.

## Get the IPA

Push this folder to a GitHub repository. The **Build IPA** action runs, and `Drift.ipa` is inside its `Drift-ipa` artifact.

## Set up the iPhone (once)

1. Sideload `Drift.ipa` with Sideloadly, AltStore, SideStore or similar. A free Apple ID works, but the app then expires every 7 days.
2. Turn on **Settings › Privacy & Security › Developer Mode**. The option appears after a sideload.
3. On your PC, get [idevice_pair](https://github.com/jkcoxson/idevice_pair/releases). Plug in the iPhone, tap Trust, and create an **RPPairing** file (not the lockdown type). Send it to the phone, for example through iCloud Drive.
4. Install [WireGuard](https://apps.apple.com/app/id1441195209) from the App Store.
5. In Drift, open Setup, import the pairing file, then tap **Send profile to WireGuard** and choose WireGuard. Allow the VPN when iOS asks.

The pairing file gives developer access to your phone. Don't share it or commit it.

## Use it

1. On Wi-Fi, switch on the Drift tunnel in WireGuard. iOS runs one VPN at a time, so turn others off.
2. Tap the map, then **Teleport here**. For a walk, turn on **Route**, tap two or more stops, then **Start route**.
3. **Stop** restores your real location. If it ever sticks, restart the iPhone.

The first start after each reboot loads Apple's developer image (about 20 MB, then cached).

## Limits

- iOS marks this location as simulated, so apps that check for that, such as Pokémon GO, can reject it.
- Anyone you share your location with will see the simulated one.

## Credits

- [idevice](https://github.com/jkcoxson/idevice) by Jackson Coxson (MIT) handles the device protocol.
- [wireguard-go](https://git.zx2c4.com/wireguard-go) (MIT) runs Drift's end of the tunnel.
- [Locus](https://github.com/ChrisMack32/Locus) by Chris Mack (MIT) showed the overall approach.
- Developer images come from [doronz88/DeveloperDiskImage](https://github.com/doronz88/DeveloperDiskImage).
