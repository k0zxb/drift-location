# Drift

Simulates your iPhone's location from the phone itself: teleport, follow a route on real paths and roads, or steer with a joystick. Needs iOS 17.4 or later.

It uses the same developer location service as Xcode. A loopback tunnel lets the app reach that service on the phone it runs on. The free WireGuard app provides one end and Drift the other, because Apple removed LocalDevVPN from the App Store in December 2026.

## Get the IPA

Push this folder to a GitHub repository. The **Build IPA** action runs, and `Drift.ipa` is inside its `Drift-ipa` artifact.

## Set up the iPhone (once)

1. Sideload `Drift.ipa` with Sideloadly, AltStore, SideStore or similar. With a free Apple ID the app expires after 7 days unless something re-signs it (see Keep it installed).
2. Turn on **Settings › Privacy & Security › Developer Mode**. The option appears after a sideload.
3. On your PC, get [idevice_pair](https://github.com/jkcoxson/idevice_pair/releases). Plug in the iPhone, tap Trust, choose **Remote pairing** (not Lockdown) and click **Create**, then **Save to file**. Send it to the phone, for example by emailing it to yourself. If idevice_pair closes at once on a PC with Intel graphics, start it with the environment variable `WGPU_BACKEND=dx12`.
4. Install [WireGuard](https://apps.apple.com/app/id1441195209) from the App Store.
5. In Drift, follow the setup guide: import the pairing file, then tap **Send profile to WireGuard** and choose WireGuard. Allow the VPN when iOS asks.

The pairing file gives developer access to your phone. Don't share it or commit it.

## Use it

1. On Wi-Fi, switch on the Drift tunnel in WireGuard. iOS runs one VPN at a time, so turn others off.
2. Pick **Teleport**, **Route** or **Joystick**.
   - Teleport: tap the map or search, then **Teleport here**.
   - Route: tap two or more stops, then **Start route**. Drag the bar to jump along it. The "…" menu sets how long to wait at each stop. GPX files can be imported under Saved > Routes.
   - Joystick: **Start here**, then drag the pad. The lock keeps you walking after you let go.
3. **Stop** restores your real location. If it ever sticks, restart the iPhone.

The first start after each reboot loads Apple's developer image (about 20 MB, then cached).

## Keep it installed

- Free Apple ID: signed for 7 days, three sideloaded apps at most. Sideloadly's automatic refresh re-signs it while the PC is on and can see the phone.
- Paid Apple Developer account: signed for up to a year.
- To update, install the new IPA over the old one with the same Apple ID. The pairing file, places and routes are kept.

## Also in the app

- **Check for problems** (in Settings) tests the pairing file, Wi-Fi, WireGuard and Developer Mode, and says what to fix.
- **Theme** has ten looks, clear to solid glass, your own colors and nine app icons.
- **Lock Screen controls** show progress and pause or stop a route.
- If iOS closes Drift mid-route, it offers to carry on from the same spot.
- Settings shows when a sideloaded install expires, and Drift can remind you the day before.

## Limits

- iOS marks this location as simulated, so apps that check for that, such as Pokémon GO, can reject it.
- Anyone you share your location with will see the simulated one.

## Credits

- [idevice](https://github.com/jkcoxson/idevice) by Jackson Coxson (MIT) handles the device protocol.
- [wireguard-go](https://git.zx2c4.com/wireguard-go) (MIT) runs Drift's end of the tunnel.
- [Locus](https://github.com/ChrisMack32/Locus) by Chris Mack (MIT) showed the overall approach.
- Developer images come from [doronz88/DeveloperDiskImage](https://github.com/doronz88/DeveloperDiskImage).
