# FlClash ISP for iOS

The iOS app saves one HTTPS subscription and one authenticated SOCKS5 exit. The
Packet Tunnel extension routes VPN-captured TCP through a subscription node and
then that exit. It uses routed DNS over HTTPS, rejects other UDP traffic and
runs the existing Go health monitor inside the extension. If an expected IP is
set, the monitor verifies it before opening the route. It switches only the VPN
node. A subscription refresh is saved after validation and applies on reconnect.

## Build

On a Mac with Xcode, Go 1.27 and XcodeGen, check out the repository and its
submodules, then generate the framework and project:

```sh
git -c url.https://github.com/.insteadOf=git@github.com: submodule update --init --recursive
brew install xcodegen
ios/build.sh
open ios/FlClashISP.xcodeproj
```

Select the same Apple Developer Team for the app and Packet Tunnel targets. The
App IDs and provisioning profiles must include the Network Extensions capability
for a Packet Tunnel and the shared Keychain access group defined in
`ios/project.yml`. If using different bundle IDs, change the app and extension
IDs together, preserving the `.PacketTunnel` suffix, and change the Keychain
group in both targets.

The GitHub Actions workflow validates the unsigned Simulator build. VPN
permission, full routing, public exit IP, failover and recovery after a network
change require a signed build and a physical iPhone. The first release supports
compatible inline Mihomo VPN nodes with usable IPv4 endpoints.
