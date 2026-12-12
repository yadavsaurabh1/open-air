# OpenAir privacy policy

Effective 12 December 2026

OpenAir is made by Saurabh Kumar Yadav. This policy covers the OpenAir app on Android, macOS, Windows and Linux.

## The short version

OpenAir has no accounts, no ads, no analytics and no tracking. It doesn't send anything about you or your device to the developer. There is no OpenAir server.

## What OpenAir does with your traffic

OpenAir uses Android's VPN service to pass your device's traffic through a program running on the device itself. On computers it does the same through a local proxy.

- **Unblock** changes how your connections look to the network's filter. The changed traffic goes straight from your device to the websites you visit, the same as without OpenAir. Nothing passes through the developer or any other OpenAir server.
- **WARP**, when you turn it on, sends your traffic through Cloudflare's WARP network. Cloudflare's privacy policy applies to that traffic: https://www.cloudflare.com/application/privacypolicy/
- **Excluded apps** are left out of the VPN. OpenAir reads the list of installed apps on your device only to show you that list. The list never leaves the device.

OpenAir doesn't log, store or inspect the content of your traffic or the sites you visit.

## Data stored on your device

OpenAir keeps these files in its own app storage. They are not sent anywhere.

- your settings and preferences
- your WARP device keys, if you use WARP
- the Activity log, which is kept in memory and cleared when the app stops

Uninstalling OpenAir deletes all of it.

## Services OpenAir contacts

- **Cloudflare.** To set up WARP, OpenAir registers a new WARP device with Cloudflare. It sends a public key generated on your device and the time you accepted the terms. Cloudflare returns the device's WARP settings. OpenAir also asks Cloudflare (one.one.one.one) whether WARP is connected.
- **DNS services.** To look up website addresses past the network's filter, OpenAir uses encrypted DNS (DNS over HTTPS) from Cloudflare (1.1.1.1) and Google (8.8.8.8) by default, or from Quad9 or a server of your own if you pick one in the settings. These services see the names of the sites being looked up, as any DNS service does.
- **Site check.** When you check a website, OpenAir connects to that website from your device.
- **GitHub.** Copies of OpenAir downloaded from GitHub check github.com for new versions. The Google Play version doesn't, because Google Play handles its updates.

## Children

OpenAir is not directed at children and doesn't knowingly collect data from anyone.

## Changes

If this policy changes, the new version will be posted here with a new effective date.

## Contact

Questions about this policy: https://github.com/yadavsaurabh1/open-air/issues
