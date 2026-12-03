# Pitacco Pedidos — Android 1.0.0

## Deployment and QA
The separate Android package br.com.pitacco.pedidos is a locked HTTPS WebView of the order-only merchant workspace. The .teste package is a separate debug build. Deploy the shared web assets and database migrations first. Do not publish a stable package until the two-device scenario and real Bluetooth/Wi-Fi printing pass. A stable release is signed with the existing official Android signing certificate via the manually triggered pedidos-apk workflow; the merchant Downloads card only offers stable Pedidos assets with signing and SHA256 reports. No production Firebase credentials are required for this first build.

## One logical print queue
- Global acceptance and dispatch use the existing authorized store RPCs, never a second scheduler. Accepting an order on Android triggers the same server-side print job as Windows.
- Default mode: the Android app does not print if a different device is bound. It may request a deliberate manual reprint with confirmation.
- Set local routes for every enabled print sector. Choose paired classic Bluetooth SPP or a private IPv4 Wi-Fi ESC/POS printer at TCP 9100. Width comes from the shared store sector, 58/80 mm. Different local destinations can be set for normal and kitchen sectors; the Android configuration does not replace Windows printer names.
- Transfer the single binding explicitly. A shared per-store database row lock serializes the claim and transfer. Outstanding claimed/saved/uncertain work prevents transfer. Never force a transfer merely because the previous device is offline.
- Each native job is persisted before sending; a crash after attempting transmission is uncertain, not automatically retried. Server acknowledgment is not physical paper confirmation. The stale-job policy also applies.
- Android printing currently requires an open, foreground app. No Firebase background receiver or background print service is implemented in this initial build. If unattended printing is needed, retain Windows as responsible device.
- Wi-Fi means RAW ESC/POS over local network, not AirPrint, cloud print, or arbitrary vendor drivers. BLE-only printers are not supported.

## Acceptance checks before release
Two devices concurrently logged into one store: accept from either, one normal receipt per configured copy; kitchen only when enabled; switch binding with no outstanding jobs; refuse switch with in-flight/uncertain job; power loss or socket failure never auto-replays a submitted or uncertain job; old completed orders never print; permissions remain tenant-scoped; confirm ready, allocation, iFood events and completion across devices. Test Android Bluetooth permission and real 58/80mm hardware. Verify normal web panel and Windows unchanged.
