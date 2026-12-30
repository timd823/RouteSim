# RouteSim

iPhone-App zum Simulieren des Standorts. Sie läuft direkt auf dem iPhone über **LocalDevVPN**, ganz ohne Mac.

- **Fester Standort**: Punkt auf der Karte antippen oder suchen.
- **Routen**: zu Fuß, mit dem Fahrrad, mit dem Auto (Apple-Karten-Routen), mit eigenen Zwischenpunkten oder als GPX-Import.
- **Zug**: echte Verbindungen aus dem Fahrplan mit allen Zwischenhalten, auch mit Umstieg und wenn der Bahnhof einige Kilometer außerhalb liegt. Der Zug fährt die Gleise ab, bremst in Kurven, hält an jeder Station bis 0 km/h, wartet und beschleunigt wieder.
- **Realistische Geschwindigkeit**: einstellbares Tempo, das sich auch während der Fahrt ändern lässt. Beschleunigen, Kurvenbremsung, leichte natürliche Tempo-Schwankung und ein Knopf „Bremsen & halten“.
- **Stabil**: Die Simulation endet nur, wenn du auf **Stopp** tippst. Bricht die Verbindung ab, verbindet RouteSim endlos neu und schickt dir eine Mitteilung. Im Hintergrund bleibt die App über Standort-Updates und optional stilles Audio wach. Nach einem Neustart der App wird die letzte Sitzung fortgesetzt.
- **Kontrolle**: Die App zeigt an, welchen Standort iOS gerade wirklich meldet („iPhone bestätigt“).

> Der simulierte Standort gilt immer für **alle Apps**. iOS bietet ohne Jailbreak keine Auswahl einzelner Apps.

## IPA herunterladen

Jeder Push auf `main` baut per GitHub Action eine **unsignierte IPA**:

- Unter **Releases → „RouteSim (neuester Build)“** liegt `RouteSim.ipa`.
- Alternativ unter **Actions → Build IPA → Artifacts**.

Installieren lässt sie sich mit SideStore, AltStore, LiveContainer oder Sideloadly, die die IPA mit deiner Apple-ID signieren.

## Einrichtung auf dem iPhone

1. **Entwicklermodus** einschalten: Einstellungen › Datenschutz & Sicherheit › Entwicklermodus.
2. **LocalDevVPN** installieren und einschalten.
3. **Koppeln** (ab iOS 27, ohne Computer und ohne Datei): Tab **Verbindung › Mit diesem iPhone koppeln**, dann in den iOS-Einstellungen unter **Datenschutz & Sicherheit › Entwicklermodus › Andere Geräte** auf **RouteSim** tippen und den 6-stelligen Code eingeben. Der Code erscheint in der Dynamic Island (Live-Aktivität) und zusätzlich als Mitteilung. Danach verbindet sich RouteSim selbst. Eine vorhandene Pairing-Datei bleibt als Sicherungskopie erhalten, zurück geht es mit **Zur vorherigen Kopplung wechseln**.

   Alternativ eine **Pairing-Datei** holen, zum Beispiel mit StikDebug: **Einstellungen › Pair a Device › Pair iPhone or iPad**, danach **Export Pairing File** tippen und im Teilen-Menü **RouteSim** wählen. RouteSim übernimmt die Datei automatisch. Diese StikDebug-Dateien (RemotePairing) verbinden sich über den `remotepairing`-Dienst des iPhones; den Port sucht RouteSim selbst per Bonjour, wie StikDebug. Klassische Pairing-Dateien (iloader, `jitterbugpair`, SideStore) gehen weiterhin, auch über **Verbindung › Pairing-Datei importieren**.
4. **Developer Disk Image** mounten: Tab **Verbindung › Herunterladen & mounten**. Das muss nach jedem Neustart des iPhones wieder passieren.
5. Auf der **Karte** einen Modus wählen, Start und Ziel setzen und **Losfahren** antippen.

## Projektaufbau

| Pfad | Inhalt |
| --- | --- |
| `Packages/RouteSimCore` | Plattformunabhängiger Kern: Geometrie, Geschwindigkeitsprofil, Simulator, GPX, Zugsuche (Transitous, OpenStreetMap). Mit Tests. |
| `RouteSim/Bridge` | Kleine C-Schicht über [idevice](https://github.com/jkcoxson/idevice) (Tunnel, Standortdienst, Heartbeat, Disk-Image, Koppeln per Code). |
| `RouteSim/App` | SwiftUI-App. |
| `RouteSimWidget` | Live-Aktivität, die den Code beim Koppeln anzeigt. |
| `Tests/PairingSimulator` | Spielt im Linux-Test das iPhone beim Koppeln per Code. |
| `scripts/build-idevice.sh` | Baut idevice (fester Commit) als statische Bibliothek. |
| `.github/workflows/build-ipa.yml` | Tests unter Linux und IPA-Build auf macOS. |

Tests lokal ausführen (Linux oder Mac):

```bash
cd Packages/RouteSimCore && swift test      # oder: docker run --rm -v "$PWD":/pkg -w /pkg swift:6.1 swift test
./scripts/test-bridge-linux.sh              # C-Brücke gegen idevice linken und testen
```

## Hinweise

- Zugverbindungen kommen vom freien Fahrplandienst [Transitous](https://transitous.org). Dafür werden Start und Ziel dorthin geschickt. Findet er nichts, sucht RouteSim in OpenStreetMap (© OpenStreetMap-Mitwirkende, ODbL) über die Overpass API.
- idevice steht unter MIT-Lizenz. Bei Beiträgen zu idevice selbst gilt dessen [AI-Richtlinie](https://github.com/jkcoxson/idevice/blob/master/AI.md).
- Nutze die App nur auf deinem eigenen Gerät und nicht, um andere Personen zu täuschen.
