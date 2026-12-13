#!/usr/bin/env python3
"""
GPT-Researcher Backend Server Startup Script

Run this to start the research API server.
"""

import uvicorn
import os
import sys

# Add the backend directory to Python path
backend_dir = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, backend_dir)
# The canonical runtime module lives at backend.runtime; make sure the repo
# root is importable even when this file is run as a script.
repo_root = os.path.dirname(backend_dir)
if repo_root not in sys.path:
    sys.path.insert(0, repo_root)

# Initialize the product runtime (GPTR_DATA_DIR, .env, working directory)
# the same way main.py does, so starting from any directory behaves alike.
from backend.runtime import init_runtime

init_runtime()

if __name__ == "__main__":
    # Start the server. reload_dirs keeps the reload watcher on the backend
    # code, as when the working directory used to be backend/; the process
    # working directory is now the data directory, and watching it would
    # restart the server on every report write.
    uvicorn.run(
        "server.app:app",
        host="0.0.0.0", 
        port=8000, 
        reload=True,
        reload_dirs=[backend_dir],
        log_level="info"
    )


