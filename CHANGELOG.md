# Changelog

Der Abschnitt der aktuellen Version und „Als Nächstes“ erscheinen automatisch auf der Release-Seite.

## Als Nächstes

- Was auf deinem iPhone beim Test von 1.4.0 auffällt
- Idee: Abfahrtszeit für Züge selbst wählen

## 1.4.0

**Der Standort bleibt**

- Ein **fester Standort** bleibt auch stehen, wenn die Verbindung kurz weg ist. Beim Übergang zu Fahrrad, Auto oder Zug geht es genau von dort weiter, ohne Sprung.
- Liegt der Bahnhof ein Stück entfernt, geht es erst dorthin und dann mit dem Zug weiter
- Bricht die Verbindung mitten in der Fahrt ab oder beendet iOS die App, macht RouteSim genau an der Stelle weiter, an der das iPhone gerade steht. Auch eine Pause und die Rückfahrt bleiben erhalten.
- Im Hintergrund wird RouteSim besser wach gehalten und von iOS neu gestartet, falls es doch beendet wurde
- Ist RouteSim länger als drei Minuten ungewollt weg, bekommst du eine Mitteilung
- Nach „Stopp“ prüft RouteSim, ob der echte Standort wirklich zurück ist, und versucht es sonst weiter

**Mobile Daten**

- Klappt die Verbindung über mobile Daten nicht, führt dich eine Karte durch: **mobile Daten kurz ausschalten, warten, wieder einschalten**. Danach läuft es mit mobilen Daten weiter.
- Alles läuft jetzt über eine einzige Verbindung, die den Wechsel zwischen WLAN und mobilen Daten übersteht

**Behoben**

- Eine hängende Anfrage kann die App nicht mehr blockieren oder beenden
- Ein spätes „Stopp“ kann eine neue Fahrt nicht mehr löschen
- Züge mit sehr kurzen Abständen zwischen den Halten kommen pünktlich an, verspätete Züge rasen nicht mehr
- War die App im Hintergrund kurz angehalten, springt der Standort danach nicht mehr nach vorn (vorher bis zu 270 m bei einem schnellen Zug)
- An Wendepunkten, zum Beispiel bei „Hin und zurück“, bleibt der Standort nicht mehr stehen und springt dann. Autos wenden jetzt langsam.
- „Von vorne“, auf dem Rückweg gewählt, springt nicht mehr zum Ziel
- Fährt dein Zug ab, während du noch planst, steigst du trotzdem am Bahnhof ein statt mitten auf der Strecke
- Ein Tipp auf die Karte zählt sofort. GPX-Strecken mit gleichem Start und Ziel werden im Verlauf nicht mehr verwechselt.
- Die Suche sagt, wenn das Internet fehlt

**Tests**

- Neuer Dauertest: über 400 simulierte Tage Fahrt mit Tausenden Neustarts, ohne dass sich der Standort dabei verschiebt
- Neue Aktion **Standort-Test (Simulation)**: Sie bedient die App im iPhone-Simulator, vom festen Ort zum Fahrrad und zum Zug, mit abgebrochener Verbindung, im Hintergrund, geschlossen und mit mobilen Daten. Sie misst, ob der Standort springt oder verschwindet.

Auf einem echten iPhone ist diese Version noch nicht getestet.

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
