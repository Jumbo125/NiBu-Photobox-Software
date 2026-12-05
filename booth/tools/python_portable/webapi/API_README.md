# Web-API der Photobox

Dieses Verzeichnis enthält die Python-Portierung der früheren PHP-Endpunkte aus
`booth/api/`. Es ist **kein eigenständiger Webserver**: Der laufende Server ist
`../python_server.py`. Dieser importiert die Module hier und leitet die
`/api/...`-Anfragen an die passenden Handler weiter.

## Aufbau

| Datei | Aufgabe |
| --- | --- |
| `__init__.py` | Kennzeichnet `webapi` als Python-Paket und beschreibt dessen Zweck. Enthält keine Routenlogik. |
| `config_io.py` | Gemeinsame, sichere JSON-Dateizugriffe: Pfadauflösung relativ zu `booth/config/`, Deep-Merge von Konfigurations-Patches, JSON-Lesen sowie atomisches Schreiben mit Backup-Rotation. |
| `multipart.py` | Kleiner Parser für `multipart/form-data`. Er liest Textfelder und hochgeladene Dateien aus Upload-Anfragen, etwa ZIP- und Bilddateien. |
| `routes.py` | Fachlogik sämtlicher portierter `/api/...`-Endpunkte und gemeinsame Template-Helfer. |
| `API_README.md` | Diese Übersicht. |
| `__pycache__/` | Von Python erzeugter Bytecode-Cache; gehört nicht zur Quelllogik und wird nicht manuell bearbeitet. |

## Zusammenspiel mit dem Server

`python_server.py` übernimmt HTTP-Details wie CORS, JSON-Antworten,
Datei-Downloads und das Einlesen normaler JSON-Anfragen. Die Datei registriert
die Routen explizit in `Handler.do_GET()` und `Handler.do_POST()`.

Für die drei Upload-Routen wird zuerst `multipart.parse_multipart()` aufgerufen;
alle übrigen POST-Routen erhalten den von `python_server.py` geparsten
JSON-Body. Jeder Handler aus `routes.py` sendet seine Antwort selbst über
`handler._send_json(...)` oder bei ZIP-Downloads über `handler._send_bytes(...)`.

Die API-Routen liegen unter `/api/` und werden vom Caddy-Server ohne
Pfad-Umschreibung an den Python-Server weitergeleitet.

## Routenübersicht

| Methode und Pfad | Handler in `routes.py` | Zweck / wichtige Eingaben |
| --- | --- | --- |
| `GET /api/config?file=...` | `rw_config_get` | Liest eine JSON-Konfiguration. `file` ist ein Pfad relativ zu `booth/config/`; der erlaubte Bereich wird geprüft. |
| `POST /api/config` | `rw_config_post` | Schreibt bzw. ergänzt eine JSON-Konfiguration. `file` kann als Query-Parameter oder im JSON stehen; die übrigen Felder bzw. `data` werden als Deep-Merge-Patch gespeichert. |
| `GET /api/list_folders?path=...` | `list_folders` | Liefert Unterordner und Bilddateien im Fotoarchiv. Ohne `path` wird `booth/photos/EVENTS` verwendet; Zugriffe außerhalb von `booth/photos` werden abgewiesen. |
| `GET /api/list_active_templates` | `list_active_templates` | Listet die belegten Slots unter `activeTemplate/` samt optionalem `preview.jpg`. Unterstützt Slot- und altes Einzeltemplate-Format. |
| `GET /api/read_count_of_photos` | `read_count_of_photos` | Liest `anzahl_an_foto` aus dem aktiven `template.xml`. |
| `GET /api/template_info` | `template_info` | Liest Anzahl Foto-Layer sowie Breite, Höhe und Greenwall-Flag aus der aktiven Vorlage. |
| `POST /api/session_snapshot` | `session_snapshot` | Speichert `session.json` atomar im mit `folder` angegebenen Ordner. JSON benötigt `folder` und `session`. |
| `POST /api/set_active_template` | `set_active_template` | Importiert eine oder mehrere ZIP-Dateien aus dem Multipart-Feld `zip`/`zip[]` nach `activeTemplate/1`, `activeTemplate/2`, usw. Aktualisiert `templateCount` und setzt den aktiven Pfad immer sicher auf Slot 1 zurück. |
| `POST /api/template_set_active` | `template_set_active` | Kopiert `templates/<templateName>/` nach `activeTemplate/1/`, setzt `templateCount` auf 1 und aktualisiert den aktiven Pfad. |
| `GET /api/template_editor_lade_config` | `template_editor_lade_config` | Lädt die Editor-Konfiguration `booth/config/config/config.json`; Standardsprache ist `de`. |
| `POST /api/template_editor_save_config` | `template_editor_save_config` | Speichert die Editor-Sprache. JSON-Feld `lang` ist `de` oder `en`. |
| `GET /api/template_editor_list_projects` | `template_editor_list_projects` | Listet bearbeitbare Vorlagen aus `booth/templates/*/template.xml`. |
| `POST /api/template_editor_save` | `template_editor_save` | Erzeugt bzw. aktualisiert `template.xml` aus Editor-Layern. Benötigt mindestens `templateName`, `width`, `height` und `layers`; optional u. a. `settings.greenwall` und `previewDataUrl`. |
| `POST /api/template_editor_export` | `template_editor_export` | Erstellt aus `templates/<templateName>/` (oder `activeTemplate`) einen ZIP-Download. |
| `POST /api/template_editor_import` | `template_editor_import` | Entpackt eine ZIP-Datei aus dem Multipart-Feld `zip` nach `booth/templates/` und gibt die eingelesenen Template-Daten/Layers an den Editor zurück. |
| `POST /api/template_editor_upload_asset` | `template_editor_upload_asset` | Speichert ein Bild aus dem Multipart-Feld `file` in `assets/` der Vorlage. Textfeld `templateName` ist Pflicht, `targetName` ist nur für `___greenwall.png/.jpg/.jpeg` vorgesehen. Erlaubt sind PNG, JPG/JPEG und WebP. |

| `GET /api/settings_export` | `settings_export` | Creates a ZIP with the explicitly allowed settings JSON files. |
| `POST /api/settings_import` | `settings_import` | Imports only the allowed settings files. JSON objects are merged recursively with the current installation: backup values win while newer local keys are retained. |

## Wichtige Hilfen in `routes.py`

- `_resolve_active_template_xml()` ermittelt die aktive Vorlage: zuerst den in
  `config/config/config.json` gespeicherten Pfad, dann nummerierte Slots, dann
  das alte flache Format.
- `_write_template_count()` schreibt die Zahl der aktiven Slots nach
  `config/config/active_event_config.json`.
- `_reset_active_template_path()` setzt nach Import oder Aktivierung die
  Konfiguration auf `activeTemplate/1/`. Das verhindert einen defekten Verweis,
  wenn nach mehreren Vorlagen nur noch eine importiert wird.
- `_sanitize_name()` und `_normalize_asset_src()` normalisieren Template- und
  Asset-Namen, bevor sie für Dateipfade verwendet werden.
- `resolve_template_dir_for_name()` wird zusätzlich von `python_server.py` für
  `/print/test` genutzt, wenn das Frontend ein `templateName` statt eines
  absoluten `template_dir` sendet.

## Abgrenzung zu früheren PHP-Endpunkten

`python_server_restart.php`, `cors.php` und `main_functions.php` haben keine
Entsprechung mehr: Neustarts übernimmt der Watchdog, CORS der zentrale Python-
Handler und die PHP-i18n-Hilfsfunktion wird nicht mehr benötigt. Der frühere
`test_print.php`-Wrapper ist ebenfalls entfallen; das Frontend ruft direkt
`/pyapi/print/test` auf. Die Druck-Implementierung liegt daher in
`../python_server.py`, nicht in diesem Verzeichnis.

## Änderungen vornehmen

- Neue oder geänderte `/api`-Endpunkte benötigen in der Regel zwei Anpassungen:
  die Logik in `routes.py` und die Registrierung in `../python_server.py`.
- Bei einem neuen Datei-Upload müssen zusätzlich Feldname und Übergabe im
  Multipart-Abschnitt von `Handler.do_POST()` ergänzt werden.
- Änderungen an JSON-Schreibvorgängen sollten die Hilfen aus `config_io.py`
  verwenden, wenn Deep-Merge, Pfadvalidierung oder Backup-Verhalten gewünscht
  sind.
- Fehlerantworten folgen üblicherweise dem Schema
  `{ "ok": false, "error": "..." }`; bei der generischen Config-API kommt
  zusätzlich ein stabiler `error_key` hinzu.
