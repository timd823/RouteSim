# Changelog

Der Abschnitt der aktuellen Version und „Als Nächstes“ erscheinen automatisch auf der Release-Seite.

## Als Nächstes

- Was auf deinem iPhone beim Test von 1.4.1 auffällt
- Idee: Abfahrtszeit für Züge selbst wählen

## 1.4.1

Version 1.4.0 ist auf dem iPhone beim Verbinden abgestürzt. Bitte nimm stattdessen diese.

**Behoben**

- **Absturz beim Verbinden:** Der Aufbau der Verbindung brauchte mehr Arbeitsspeicher, als iOS einem Hintergrund-Thread gibt. Er läuft jetzt in einem eigenen Thread mit genug Platz, und ein Test prüft das ab sofort mit derselben Grenze wie auf dem iPhone.
- **Disk Image ohne WLAN:** Das Mounten braucht Internet, die Verbindung aber kurz ausgeschaltete mobile Daten. Beides hat sich gegenseitig blockiert. Jetzt sagt RouteSim, sobald die Verbindung steht, dass die mobilen Daten wieder an können, und mountet dann in derselben Verbindung.
- Nach dem Mounten ist keine zweite Verbindung mehr nötig
- Das Disk Image wird schon geladen, solange Internet da ist
- „Disk Image jetzt mounten“ zeigt ohne WLAN an, wann du die mobilen Daten aus- und wieder einschalten sollst
- **Kurz am echten Standort:** Bei einem kurzen Abbruch konnte während der Fahrt für eine Sekunde dein echter Standort erscheinen. Meldete iOS den Standort nur etwas verspätet, wechselte RouteSim auf einen Dienst, der ihn beim nächsten Abbruch verliert. Jetzt bleibt es bei dem Dienst, der ihn auch ohne Verbindung hält.
- Zeigt iOS während einer Fahrt doch einmal den echten Standort, bemerkt RouteSim das, setzt den simulierten sofort neu und schreibt es ins Protokoll
- **Funkloch mit mobilen Daten:** Kam etwa 20 Sekunden lang nichts an, hat RouteSim die Verbindung selbst geschlossen und danach keine neue bekommen. Jetzt behält es sie und wartet.
- Auch wenn iOS die App kurz angehalten hatte, oder nach ein paar Fehlern, wird eine gute Verbindung nicht mehr weggeworfen
- Bei einem kurzen Abbruch während der Fahrt springt der Standort nicht mehr weit nach vorn oder zurück, auch nicht, wenn du die App schließt und wieder öffnest
- Gespeicherte Fahrten beginnen mit dem Weg zum Start, wenn du bis zu 1 km davon entfernt bist (vorher 60 m), statt dorthin zu springen
- Wird die App mehrmals direkt nach dem Öffnen beendet, wartet sie mit dem Verbinden, damit du „Stopp“ erreichst
- **Absturz durch den stillen Ton:** RouteSim spielt im Hintergrund lautlosen Ton ab, damit iOS es wach hält. Antwortete iOS dabei zu langsam, oder kam ein Headset oder Anruf dazwischen, konnte das die ganze App beenden. Das läuft jetzt getrennt von der App und einfacher.

**Tests**

- Der Standort-Test prüft jetzt auch: mobile Daten ohne Disk Image und ein Funkloch von 40 Sekunden
- Ist kein Runner frei, weicht der Test von selbst auf eine andere Art aus oder baut die App selbst, statt zu warten

Auf einem echten iPhone ist diese Version noch nicht getestet.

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
