#!/usr/bin/env python3
"""Own an ephemeral loopback socket; never attach to an existing server."""
import argparse
import json
import os
from pathlib import Path
import socket
import threading
import time


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--ready', required=True)
    parser.add_argument('--token', required=True)
    parser.add_argument('--fake', action='store_true', help=argparse.SUPPRESS)
    args = parser.parse_args()
    parent = os.getppid()

    def watch_parent():
        while True:
            time.sleep(1)
            if os.getppid() != parent:
                Path(args.ready).unlink(missing_ok=True)
                os._exit(0)

    threading.Thread(target=watch_parent, daemon=True).start()
    if args.fake:
        from fastapi import FastAPI
        app = FastAPI()
    else:
        import importlib.metadata
        if importlib.metadata.version('mlx-audio') != '0.6.3':
            raise RuntimeError('BREEZE_VERSION_MISMATCH')
        from mlx_audio.server import app
    from fastapi.responses import JSONResponse
    import uvicorn

    @app.get('/desktop/health')
    async def health():
        return JSONResponse({'instance': args.token, 'ready': True})

    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.bind(('127.0.0.1', 0))
    sock.listen(128)
    sock.setblocking(False)
    ready = Path(args.ready)
    temporary = ready.with_suffix('.tmp')
    temporary.write_text(json.dumps({'port': sock.getsockname()[1]}))
    temporary.replace(ready)
    try:
        uvicorn.Server(uvicorn.Config(app, host='127.0.0.1', access_log=False,
                                     log_level='warning')).run(sockets=[sock])
    finally:
        sock.close()
        ready.unlink(missing_ok=True)


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        import sys
        if '--ready' in sys.argv:
            path = Path(sys.argv[sys.argv.index('--ready') + 1])
            if 'BREEZE_VERSION_MISMATCH' in str(error):
                message = '当前应用已验证 MLX-Audio 0.6.3，请选择匹配的已有虚拟环境。'
            elif 'Metal' in str(error) or 'metal' in str(error):
                message = '无法访问 Metal GPU；请在本机 Finder 中启动应用，确认使用 Apple Silicon Mac。'
            else:
                message = 'Python 语音服务启动失败，请检查虚拟环境依赖及服务日志后重试。'
            path.write_text(json.dumps({'error': message}))
        raise

