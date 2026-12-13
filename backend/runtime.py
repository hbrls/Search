"""Product runtime initialization for the GPT Researcher server.

Single source of truth for where the *product service* keeps its runtime
data. The upstream engine code (``gpt_researcher/``, ``multi_agents/``) is
untouched; this module only prepares the server process at startup.

Contract:

- ``GPTR_DATA_DIR`` is the only directory variable. Unset or empty means the
  current working directory at startup (development from the repo root);
  a set value is used as-is (deployment provides an absolute path).
- All runtime data lives under that root: ``.env``, ``data/reports.json``,
  ``outputs/``, ``my-docs/`` and ``logs/`` (see ``RuntimePaths``).
- The process working directory is switched to the root exactly once at
  startup, so the upstream relative writes (``outputs/images/``,
  ``outputs/run_*/``, ``logs/screenshots/``) land there without modifying
  upstream code. The root never changes while the process runs.

Keep this module lightweight: do not import the research engine, LangGraph
or the app here.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

from dotenv import dotenv_values

DATA_DIR_ENV_VAR = "GPTR_DATA_DIR"

# Set once our explicit .env load has run so the no-argument load_dotenv()
# calls in upstream entry points (multi_agents/main.py, multi_agents/ag2)
# become no-ops instead of picking up stray .env files from the install
# tree or a parent directory. Requires python-dotenv >= 1.2.0.
_DOTENV_DISABLED_ENV_VAR = "PYTHON_DOTENV_DISABLED"


@dataclass(frozen=True)
class RuntimePaths:
    """Paths derived from the data directory. Internal, not env-overridable."""

    data_dir: Path
    env_file: Path
    report_store_path: Path
    outputs_dir: Path
    images_dir: Path
    documents_dir: Path
    logs_dir: Path

    @classmethod
    def from_data_dir(cls, data_dir: Path) -> "RuntimePaths":
        outputs_dir = data_dir / "outputs"
        return cls(
            data_dir=data_dir,
            env_file=data_dir / ".env",
            report_store_path=data_dir / "data" / "reports.json",
            outputs_dir=outputs_dir,
            images_dir=outputs_dir / "images",
            documents_dir=data_dir / "my-docs",
            logs_dir=data_dir / "logs",
        )


_paths: RuntimePaths | None = None


def init_runtime() -> RuntimePaths:
    """Initialize the product runtime once and return the derived paths.

    Idempotent: repeated calls (``main.py`` and the app module both call it)
    return the same paths without reloading ``.env`` or switching
    directories. Everything imports this module as ``backend.runtime``, so
    the module-level state below is the single shared instance.
    """
    global _paths
    if _paths is not None:
        return _paths

    # 1. Resolve the data root once, from the environment at startup.
    data_dir = Path(os.environ.get(DATA_DIR_ENV_VAR) or ".").resolve()
    paths = RuntimePaths.from_data_dir(data_dir)

    # 2. Create the fixed directory layout (parents only; report files and
    #    history are created on demand). Creation errors surface as-is.
    _create_directories(paths)

    # 3. Load the single .env, then pin the root and close auto-loading.
    _load_env_file(paths)

    # Pin the resolved root and the derived documents directory: a stray
    # GPTR_DATA_DIR/DOC_PATH entry in .env or inherited from the launch
    # environment must not move anything after this point. DOC_PATH stays
    # set for the upstream config, which reads it from the environment.
    os.environ[DATA_DIR_ENV_VAR] = str(paths.data_dir)
    os.environ["DOC_PATH"] = str(paths.documents_dir)
    os.environ[_DOTENV_DISABLED_ENV_VAR] = "true"

    # 4. Switch the working directory so upstream relative writes land
    #    under the root.
    os.chdir(paths.data_dir)

    # 5. Hand the same object to logs, ReportStore, uploads, ...
    _paths = paths
    return paths


def _create_directories(paths: RuntimePaths) -> None:
    paths.report_store_path.parent.mkdir(parents=True, exist_ok=True)
    paths.outputs_dir.mkdir(parents=True, exist_ok=True)
    paths.images_dir.mkdir(parents=True, exist_ok=True)
    paths.documents_dir.mkdir(parents=True, exist_ok=True)
    paths.logs_dir.mkdir(parents=True, exist_ok=True)
    (paths.logs_dir / "screenshots").mkdir(parents=True, exist_ok=True)


def _load_env_file(paths: RuntimePaths) -> None:
    """Load ``<data_dir>/.env`` with ``override=False`` semantics.

    ``dotenv_values()`` + ``setdefault`` is used instead of ``load_dotenv()``
    so this one authoritative load still happens even when the process
    environment already disables dotenv via ``PYTHON_DOTENV_DISABLED``.
    Existing process environment variables always win over file values.
    A missing .env is fine: the process environment alone may be enough.
    """
    if not paths.env_file.is_file():
        return
    for key, value in dotenv_values(paths.env_file).items():
        if value is None:
            continue
        os.environ.setdefault(key, value)
