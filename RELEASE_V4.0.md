# Release V4.0

## Wichtiger Hinweis

Dieser Release enthält **keinen PHP-Server mehr**. Die Software wurde vollständig
auf den PHP-freien Stand (`without_php_dev`) umgestellt. Falls noch eine
PHP-basierte Installation benötigt wird, ist dafür der ältere Branch **3.1**
("letzter PHP-Stand") zu verwenden.

## Änderungen in diesem Release

- **Editor-Fix**: PNG-Ebenen mit transparenten Bereichen lassen sich jetzt
  korrekt "durchklicken" – liegt unter einer transparenten Stelle eine andere
  Bildebene, wird diese beim Klicken selektiert statt der (unsichtbaren)
  Bounding-Box der obersten Ebene.
- Diverse kleinere Fixes und Aufräumarbeiten im Zuge der Umstellung auf den
  PHP-freien Zweig (siehe Commit-Historie seit V3.0 für Details).
- Readme und Projektstruktur aktualisiert.

## Hinweis für Tester

Dieses Release ist auf dem Release-PC zu testen. Bei Problemen mit `git pull`
(„There is no tracking information for the current branch“) muss zuerst der
Tracking-Branch gesetzt werden, siehe Git-Hinweise.
