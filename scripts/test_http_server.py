"""Local test fixture for redirect and HTTP transport verification; no cloud calls."""
if __name__ == '__main__':
    import argparse
    import json
    from pathlib import Path
    import socket
    from fastapi import FastAPI
    from fastapi.responses import JSONResponse, RedirectResponse
    import uvicorn
    parser = argparse.ArgumentParser()
    parser.add_argument('--ready'); parser.add_argument('--token')
    args = parser.parse_args()
    app = FastAPI()
    count = {'sink_requests': 0}
    @app.get('/desktop/health')
    async def health(): return {'instance': args.token, 'ready': True}
    @app.post('/v1/chat/completions')
    async def redirect(): return RedirectResponse('/sink', status_code=307)
    @app.post('/sink')
    async def sink():
        count['sink_requests'] += 1
        return {'choices': [{'message': {'content': 'must not reach'}}]}
    @app.get('/stats')
    async def stats(): return count
    sock = socket.socket(); sock.bind(('127.0.0.1', 0)); sock.listen(128); sock.setblocking(False)
    Path(args.ready).write_text(json.dumps({'port': sock.getsockname()[1]}))
    uvicorn.Server(uvicorn.Config(app, access_log=False, log_level='error')).run(sockets=[sock])
