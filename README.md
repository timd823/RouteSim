# RouteSim

iPhone-App zum Simulieren des Standorts. Sie läuft direkt auf dem iPhone über **LocalDevVPN**, ganz ohne Mac.

- **Fester Standort**: Punkt auf der Karte antippen oder suchen. Mit **Von hier losfahren** beginnt eine Fahrt genau dort, ohne dass der Standort zwischendurch zurückspringt.
- **Routen**: zu Fuß, mit dem Fahrrad, mit dem Auto (Apple-Karten-Routen), mit eigenen Zwischenpunkten oder als GPX-Import.
- **Zug**: echte Verbindungen aus dem Fahrplan mit allen Zwischenhalten, auch mit Umstieg und wenn der Bahnhof einige Kilometer außerhalb liegt. Der Zug fährt die Gleise ab, bremst in Kurven, hält an jeder Station bis 0 km/h, wartet und beschleunigt wieder.
- **Realistische Geschwindigkeit**: einstellbares Tempo, das sich auch während der Fahrt ändern lässt. Beschleunigen, Kurvenbremsung, leichte natürliche Tempo-Schwankung und ein Knopf „Anhalten“.
- **km/h in GPS-Apps** (iOS 27+): Während einer Fahrt bekommt iOS auch Tempo und Richtung, sodass Navigations- und Tacho-Apps km/h anzeigen. Die Karte zeigt an, welches Tempo iOS den Apps wirklich meldet. Geht das auf einem iPhone nicht, läuft der Standort ohne Tempo weiter. Abschaltbar in den Einstellungen.
- **Liquid Glass** ab iOS 26, darunter eine Variante mit unscharfem Material.
- **Echte Tempolimits** (nur Auto): 30, 50, Landstraße und Autobahn aus OpenStreetMap, dazu ab und zu eine rote Ampel. Beides abschaltbar.
- **Züge nach Fahrplanzeit**: Der Zug fährt zur echten Uhrzeit ab, hält so lange wie im Fahrplan und passt sein Tempo an. In den Einstellungen abschaltbar, dann fährt er sofort los.
- **Favoriten und Verlauf**: Alles Gestartete landet im Verlauf und lässt sich mit einem Tipp noch einmal starten.
- **Dynamic Island und Sperrbildschirm** bei Auto- und Zugfahrten: Tempo, nächster Halt, Ankunft, Anhalten und Stopp.
- **Richtet sich selbst ein**: Ist LocalDevVPN aus, öffnet RouteSim es, es verbindet sich und springt zurück. Fehlt nach einem Neustart das Developer Disk Image, wird es automatisch geladen und gemountet.
- **Auch mit mobilen Daten**: RouteSim verbindet sich gezielt über LocalDevVPN und sucht den Port notfalls selbst. Klappt es nicht, mobile Daten kurz aus- und wieder einschalten; die App führt dich durch. Hakt es, zeigt **Verbindung › Verbindung testen**, an welcher Stelle.
- **Stabil**: Die Simulation endet nur, wenn du auf **Stopp** tippst. Bricht die Verbindung ab, verbindet RouteSim endlos neu und schickt dir eine Mitteilung. Im Hintergrund bleibt die App über Standort-Updates und optional stilles Audio wach. Nach einem Neustart der App geht es genau an der Stelle weiter, an der das iPhone steht.
- **Kontrolle**: Die App zeigt an, welchen Standort iOS gerade wirklich meldet („Bestätigt“).

> Der simulierte Standort gilt immer für **alle Apps**. iOS bietet ohne Jailbreak keine Auswahl einzelner Apps.

## IPA herunterladen

Jeder Push auf `main` baut per GitHub Action eine **unsignierte IPA**:

- Unter **Releases** ist **Latest** die auf einem iPhone getestete Version, **Beta** der neueste Build. Die Versionsnummer steht im Titel.
- Alternativ unter **Actions → Build IPA → Artifacts**.

Installieren lässt sie sich mit SideStore, AltStore, LiveContainer oder Sideloadly, die die IPA mit deiner Apple-ID signieren.

## Einrichtung auf dem iPhone

1. **Entwicklermodus** einschalten: Einstellungen › Datenschutz & Sicherheit › Entwicklermodus.
2. **LocalDevVPN** installieren. Einschalten übernimmt RouteSim.
3. **Koppeln** (ab iOS 27, ohne Computer): Tab **Verbindung › Mit diesem iPhone koppeln**, dann in den iOS-Einstellungen unter **Datenschutz & Sicherheit › Entwicklermodus › Andere Geräte** auf **RouteSim** tippen und den 6-stelligen Code eingeben. Der Code erscheint in der Dynamic Island (Live-Aktivität) und zusätzlich als Mitteilung. Danach verbindet sich RouteSim selbst.
4. Auf der **Karte** einen Modus wählen, Start und Ziel setzen und **Losfahren** antippen. Das Developer Disk Image mountet RouteSim beim ersten Start nach einem Neustart selbst.

## Projektaufbau

| Pfad | Inhalt |
| --- | --- |
| `native` | Eigene Ergänzungen zu idevice: Fahrt mit Tempo (`rs_motion.rs`), Standortdienst mit Zeitlimits (`rs_dvt.rs`), ein gemeinsamer Tunnel (`rs_net.rs`), Korrekturen am TCP-Stack (`patches`). |
| `Packages/RouteSimCore` | Plattformunabhängiger Kern: Geometrie, Geschwindigkeitsprofil, Simulator, GPX, Zugsuche (Transitous, OpenStreetMap), Tempolimits, Favoriten. Mit Tests. |
| `RouteSim/Bridge` | Kleine C-Schicht über [idevice](https://github.com/jkcoxson/idevice) (Tunnel, Standortdienst, Heartbeat, Disk-Image, Koppeln per Code). |
| `RouteSim/App` | SwiftUI-App. |
| `RouteSimWidget` | Live-Aktivitäten: Code beim Koppeln und laufende Fahrt. |
| `Tests/PairingSimulator` | Spielt im Linux-Test das iPhone beim Koppeln per Code. |
| `scripts/build-idevice.sh` | Baut idevice (fester Commit) als statische Bibliothek. |
| `Tests/Simulation`, `simulation.yml` | Standort-Test: die echte App im iOS-Simulator gegen ein nachgebautes iPhone. |
| `.github/workflows/simulation.yml` | Führt ihn bei jedem Push aus, oder von Hand unter **Actions → Standort-Test (Simulation)**. Das Ergebnis steht in der Zusammenfassung des Laufs. |
| `.github/workflows/promote.yml` | Macht die getestete Beta zu „Latest“. |
| `.github/workflows/build-ipa.yml` | Tests unter Linux und IPA-Build auf macOS. |

Tests lokal ausführen (Linux oder Mac):

```bash
cd Packages/RouteSimCore && swift test      # oder: docker run --rm -v "$PWD":/pkg -w /pkg swift:6.1 swift test
./scripts/test-bridge-linux.sh              # C-Brücke gegen idevice linken und testen
```

## Hinweise

- Zugverbindungen kommen vom freien Fahrplandienst [Transitous](https://transitous.org). Dafür werden Start und Ziel dorthin geschickt. Findet er nichts, sucht RouteSim in OpenStreetMap (© OpenStreetMap-Mitwirkende, ODbL) über die Overpass API. Für Tempolimits wird der Verlauf der Autoroute an die Overpass API geschickt.
- idevice steht unter MIT-Lizenz. Bei Beiträgen zu idevice selbst gilt dessen [AI-Richtlinie](https://github.com/jkcoxson/idevice/blob/master/AI.md).
- Nutze die App nur auf deinem eigenen Gerät und nicht, um andere Personen zu täuschen.
