# Changelog

Der Abschnitt der aktuellen Version und „Als Nächstes“ erscheinen automatisch auf der Release-Seite.

## Als Nächstes

- Ideen: Fußweg zum Bahnhof mitsimulieren, Abfahrtszeit für Züge selbst wählen

## 1.3.0

**Mobile Daten**

- RouteSim verbindet sich jetzt gezielt über LocalDevVPN. Ohne WLAN konnte iOS die Verbindung sonst über das Mobilfunknetz schicken, wo sie ins Leere läuft.
- Der Port des iPhone-Dienstes wird gemerkt und notfalls auf dem iPhone selbst gesucht. Bisher ging das nur per Bonjour, und das ist auf WLAN angewiesen.
- Wechselt das iPhone zwischen WLAN und mobilen Daten, verbindet sich RouteSim bei Bedarf sofort neu
- Hinweis, wenn mobile Daten für RouteSim in den iOS-Einstellungen aus sind

**Neu**

- **Verbindung testen** (Tab „Verbindung“) prüft Netz, LocalDevVPN, Port, Kopplung und Disk Image einzeln und sagt, was zu tun ist. Das Ergebnis lässt sich teilen.

Auf einem echten iPhone ohne WLAN ist diese Version noch nicht getestet.

## 1.2.2

- Bei „Hin und zurück“ sind rote Ampeln auch auf dem Rückweg Ampeln und keine Bahnhöfe
- Nach „Anhalten“ zeigt die Dynamic Island sofort „Bremst“

## 1.2.1

**Behoben**

- Züge halten den Fahrplan jetzt ein. Bisher bremsten sie in Kurven viel zu stark: Ein ICE Hamburg–Berlin war bis zu 10 Minuten zu spät und raste dazwischen mit 300 km/h.
- Hat ein Zug Verspätung, zum Beispiel nach „Anhalten“, stimmt die angezeigte Ankunft jetzt
- „Sofort starten“ bei einem schon abgefahrenen Zug beginnt am ersten Bahnhof statt mitten auf der Strecke
- Ist der geplante Zug inzwischen weg, sucht RouteSim beim Zurückkehren die nächsten
- Dynamic Island und Sperrbildschirm zeigen kein veraltetes Tempo mehr, wenn iOS die App beendet hat. Weggewischt bleibt die Anzeige während der Fahrt weg.
- Die Suche zeigt nicht mehr „Keine Ergebnisse“, während sie noch sucht
- Der GPX-Export teilt nie mehr die vorherige Route

**Schöner**

- Lange Routen brauchen viel weniger Speicher und Rechenzeit, App-Start und Karte sind dadurch flüssiger
- Zugauswahl mit Fahrzeit und Zugnummer
- Fahrtbalken mit deutlicherem Fortschritt, wie in der Dynamic Island
- Uhrzeit oben bleibt über der Karte lesbar
- Am Sperrbildschirm steht jetzt auch „Rote Ampel“

## 1.2.0

**Neu**

- **Von hier losfahren**: Aus einem festen Standort heraus eine Fahrt planen (zu Fuß, Fahrrad, Auto, Zug). Der Standort springt dabei nicht zurück, es geht genau dort weiter.
- **Favoriten und Verlauf**: Alles Gestartete landet im Verlauf. Mit dem Stern wird es zum Favoriten, ein Tipp startet es wieder.
- **Dynamic Island und Sperrbildschirm** bei Auto- und Zugfahrten: Tempo, nächster Halt, Ankunft, Anhalten und Stopp.
- **Echte Tempolimits** beim Auto: 30, 50, Landstraße und Autobahn, mit Verkehrsschild am Tacho. Dazu ab und zu eine rote Ampel.
- **Züge nach Fahrplanzeit**: Abfahrt, Halte und Ankunft wie im echten Fahrplan. „Sofort abfahren“ zieht den ganzen Fahrplan vor. In den Einstellungen abschaltbar.
- **LocalDevVPN schaltet sich selbst ein**: Ist es aus, öffnet RouteSim die App, sie verbindet sich und springt zurück.
- **Disk Image wird automatisch gemountet**, wenn es nach einem Neustart fehlt.

**Schöner**

- Animation beim Losfahren und beim Setzen des Standorts, mit Vibration
- Aufgeräumte Planung: Die Route wird sofort berechnet, wenn Start und Ziel gewählt sind
- Neue Suche mit „Aktueller Ort“, „Auf der Karte wählen“ und zuletzt benutzten Orten
- Voraussichtliche Ankunft während der Fahrt, schräge Kartenansicht
- Verbindung und Einstellungen neu sortiert

**Behoben**

- Ein GPX-Import im Modus „Fest“ ging sofort wieder verloren
- Ein Neustart direkt nach „Stopp“ konnte kurz als „Nicht verbunden“ erscheinen

## 1.1.0

- km/h in GPS-Apps (ab iOS 27)
- Neues Glas-Design ab iOS 26
- Versionsnummer in der App und im Release
