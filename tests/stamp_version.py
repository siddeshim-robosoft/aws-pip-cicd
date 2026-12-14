#!/usr/bin/env python3
"""Record the build time and source revision in the deployment bundle."""

import json
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path


def replace_text(html, element_id, value):
    pattern = r'(id="{0}">)(.*?)(</)'.format(re.escape(element_id))
    updated, count = re.subn(pattern, r"\g<1>{0}\g<3>".format(value), html, count=1, flags=re.DOTALL)
    if count != 1:
        raise SystemExit("ERROR: could not stamp #{0} in index.html".format(element_id))
    return updated


def main():
    root = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(".").resolve()
    version_path = root / "app" / "version.json"
    html_path = root / "app" / "index.html"
    data = json.loads(version_path.read_text(encoding="utf-8"))
    revision = os.environ.get("CODEBUILD_RESOLVED_SOURCE_VERSION") or "local"
    data["deployedAt"] = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    data["sourceRevision"] = revision[:12]
    version_path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    html = html_path.read_text(encoding="utf-8")
    html = replace_text(html, "deploy-time", data["deployedAt"])
    html = replace_text(html, "source-revision", data["sourceRevision"])
    html = replace_text(html, "app-version", data["version"])
    html_path.write_text(html, encoding="utf-8")
    print("Stamped {0} version={1} deployedAt={2}".format(version_path, data["version"], data["deployedAt"]))


if __name__ == "__main__":
    main()
