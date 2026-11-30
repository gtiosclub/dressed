#!/usr/bin/env python3
"""Stage only contribution exports for Firebase deployment; never deploys by itself."""
import shutil
import tempfile
from pathlib import Path

repo = Path(__file__).resolve().parents[1]
stage = Path(tempfile.mkdtemp(prefix="dressed-contribution-deploy-"))
for name in ("firebase.json", ".firebaserc", "firestore.rules", "firestore.indexes.json", "storage.rules"):
    shutil.copy2(repo / name, stage / name)
shutil.copytree(repo / "admin", stage / "admin")
source = stage / "backend/functions"
source.mkdir(parents=True)
for name in ("package.json", "package-lock.json", "contributions.js"):
    shutil.copy2(repo / "backend/functions" / name, source / name)
(source / "index.js").write_text(
    'import { initializeApp } from "firebase-admin/app";\n'
    'initializeApp();\n'
    'export { contributionApi, cleanupAbandonedContributionUploads } from "./contributions.js";\n'
)
modules = repo / "backend/functions/node_modules"
if modules.is_dir():
    (source / "node_modules").symlink_to(modules, target_is_directory=True)
print(stage / "firebase.json")
