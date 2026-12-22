# OpenAir privacy policy

Effective 22 December 2026

OpenAir is made by Saurabh Kumar Yadav. This policy covers the OpenAir app on Android, macOS, Windows and Linux.

## The short version

OpenAir has no accounts, no ads, no analytics and no tracking. It sends nothing to the developer by itself. The one exception is a problem report, and only when you write one and press Send.

## What OpenAir does with your traffic

OpenAir uses Android's VPN service to pass your device's traffic through a program running on the device itself. On computers it does the same through a local proxy.

- **Unblock** changes how your connections look to the network's filter. The changed traffic goes straight from your device to the websites you visit, the same as without OpenAir. Nothing passes through the developer or a server of ours.
- **WARP**, when you turn it on, sends your traffic through Cloudflare's WARP network. Cloudflare's privacy policy applies to that traffic: https://www.cloudflare.com/application/privacypolicy/
- **Excluded apps** are left out of the VPN. OpenAir reads the list of installed apps on your device only to show you that list. The list never leaves the device.

- **Share with other devices**, when you turn it on, lets devices you allow on the same network use this device's connection. OpenAir counts how much each one uses, and nothing else about it.

OpenAir doesn't store or inspect the content of your traffic. The Activity log can name a site OpenAir had trouble with, or one it looked up or sent another way. It stays on your device.

## Data stored on your device

OpenAir keeps these files in its own app storage. They are not sent anywhere.

- your settings and preferences
- your WARP device keys, if you use WARP
- the Activity log
- networks you have used, if you turn on Connect by network: their router's address, and a name if you give one
- a history of when the network was down

Uninstalling OpenAir deletes all of it.

## Services OpenAir contacts

- **Cloudflare.** To set up WARP, OpenAir registers a new WARP device with Cloudflare. It sends a public key generated on your device and the time you accepted the terms. Cloudflare returns the device's WARP settings. OpenAir also asks Cloudflare (one.one.one.one) whether WARP is connected.
- **DNS services.** To look up website addresses past the network's filter, OpenAir uses encrypted DNS (DNS over HTTPS) from Cloudflare (1.1.1.1) and Google (8.8.8.8) by default, or from Quad9 or a server of your own if you pick one in the settings. These services see the names of the sites being looked up, as any DNS service does.
- **Site check.** When you check a website, OpenAir connects to that website from your device.
- **Connectivity checks.** To tell whether the network is up, OpenAir loads small test pages from Google (connectivitycheck.gstatic.com), and from Microsoft (msftconnecttest.com) and Mozilla (detectportal.firefox.com) when the first one fails.
- **Server ping.** While that page is open, OpenAir sends small packets to Amazon Web Services' ping servers.
- **Speed test.** While a test runs, OpenAir exchanges test data with Cloudflare, or the LibreSpeed server you picked.
- **Connect by network and Find what works.** If you use these, OpenAir opens a few well-known sites that networks often block, such as Reddit and Steam, to see whether they load.
- **GitHub.** Copies of OpenAir downloaded from GitHub check github.com for new versions. The Google Play version doesn't, because Google Play handles its updates.

## Problem reports

A report holds what you typed, OpenAir's log, its settings, its version and your system's version. Before you see it, OpenAir takes out account keys, your user name, your computer's name, public IP addresses, network names and, unless you choose to include them, the names of sites. You can read the whole text before sending.

When you press Send, the report goes to the developer's server, which runs on Cloudflare, and is deleted after 30 days. If you add a way to reach you, it is used only to answer you. Saving a report to a file or copying it sends nothing.

## Children

OpenAir is not directed at children and doesn't knowingly collect data from anyone.

## Changes

If this policy changes, the new version will be posted here with a new effective date.

## Contact

Questions about this policy: https://github.com/yadavsaurabh1/open-air/issues
