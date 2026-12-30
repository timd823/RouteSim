# RouteSim

- **Version:** Wunsch des Nutzers: Bei jeder Änderung an der App die Version in `project.yml` (`MARKETING_VERSION`) erhöhen, im selben Push.
  - Kleine Änderung oder Fehlerbehebung: letzte Stelle (1.1.0 → 1.1.1).
  - Großes Update (neue Funktion, neues Design): mittlere Stelle (1.1.1 → 1.2.0).
- Direkt auf `main` pushen, ohne Pull Request. Jeder Push baut die IPA und ersetzt das Vorab-Release „beta“.
- „latest“ bleibt die Version, die der Nutzer auf seinem iPhone getestet hat. Erst wenn er sagt, dass die Beta läuft: ihre Version in die Datei `LATEST` schreiben und nur diese Datei pushen. `promote.yml` macht dann genau diese IPA zu „latest“.
- **Changelog:** Zu jeder Version gehört ein Abschnitt in `CHANGELOG.md` (für Nutzer verständlich), dazu „Als Nächstes“ aktuell halten. Beides landet auf der Release-Seite, ohne Abschnitt schlägt der Build fehl.
