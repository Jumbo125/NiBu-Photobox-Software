import json
import os
import sys
from pathlib import Path
from tempfile import NamedTemporaryFile


def initialize(booth: Path, defaults: Path) -> None:
    config_dir = booth / "config" / "config"
    config_dir.mkdir(parents=True, exist_ok=True)

    for name in ("config.json", "camera_config.json", "render_config.json", "active_event_config.json"):
        target = config_dir / name
        if target.is_file():
            continue

        legacy = config_dir.parent / name
        if legacy.is_file():
            content = legacy.read_bytes()
        else:
            data = json.loads((defaults / name).read_text(encoding="utf-8"))
            if name == "config.json":
                python_dir = booth / "tools" / "python_portable"
                data["python"]["Path"] = sys.executable
                data["python"]["renderConfig"] = str(config_dir / "render_config.json")
                data["app"]["python_server"] = str(python_dir / "python_server.py")
                data["activeTemplate"]["path"] = str(booth / "activeTemplate" / "1") + "/"
            elif name == "active_event_config.json":
                event = data["active_event"]
                event["photo_storage_path"] = str(booth / "EVENTS" / event["eventName"])
                event["config_path"] = str(target)
            content = (json.dumps(data, ensure_ascii=False, indent=2) + "\n").encode("utf-8")

        # Publish the complete file without replacing settings created by another process.
        with NamedTemporaryFile(dir=config_dir) as temporary:
            temporary.write(content)
            temporary.flush()
            try:
                os.link(temporary.name, target)
            except FileExistsError:
                if not target.is_file():
                    raise


if __name__ == "__main__":
    launcher = Path(__file__).resolve().parent
    initialize(Path(sys.argv[1]) / "booth", launcher / "linux-defaults")
