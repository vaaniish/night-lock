#!/usr/bin/python3
"""Privileged NightLock entry point. No action happens merely by importing it."""
import argparse
import json
import logging
from logging.handlers import RotatingFileHandler
import os
from pathlib import Path
import sys
import time
import threading

# Installed directory is root-owned; -I ignores PYTHONPATH and the caller's working directory.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core
import runtime


def require_root():
    if os.geteuid() != 0:
        raise SystemExit('Run this command with sudo. Do not send your administrator password in chat.')


def serve():
    require_root()
    config = json.loads(core.read_secure(core.CONFIG))
    marker = json.loads(core.read_secure(core.RUNTIME))
    if marker['paused']:
        runtime.detached_finalizer(config['targetUID'])
        return
    state = json.loads(core.read_secure(core.STATE_DIR / 'state.json', private=True))
    secret_path = core.STATE_DIR / 'secret.json'
    try:
        secret, confirmation_counter = runtime.read_pairing_secret(secret_path)
    except FileNotFoundError:
        secret, confirmation_counter = None, None
    policy = core.Policy(config, secret, state,
                         lambda value: core.atomic_json(core.STATE_DIR / 'state.json', value),
                         confirmation_counter=confirmation_counter)
    boot_resume = False if policy.state['paused'] else runtime.resume_after_boot(policy, runtime.boot_session_id())
    if policy.state['paused']:
        runtime.persist_pause(policy.state['reason'])
        runtime.detached_finalizer(config['targetUID'])
        return
    if os.path.lexists(core.SOCKET):
        import stat
        info = os.lstat(core.SOCKET)
        if not stat.S_ISSOCK(info.st_mode) or info.st_uid != 0:
            raise SystemExit('Unexpected socket path; refusing to replace it')
        os.unlink(core.SOCKET)
    controller = runtime.Controller(policy, boot_resume=boot_resume)
    with runtime.Server(core.SOCKET, controller) as server:
        os.chmod(core.SOCKET, 0o666)
        threading.Thread(target=runtime.watchdog, args=(controller,), daemon=True).start()
        server.serve_forever(poll_interval=0.25)


def rollback(deadline, generation, uid):
    require_root()
    while time.time() < deadline:
        marker = json.loads(core.read_secure(core.RUNTIME))
        if marker['generation'] != generation or marker['paused']:
            return
        time.sleep(min(0.5, max(0, deadline - time.time())))
    marker = json.loads(core.read_secure(core.RUNTIME))
    if marker['generation'] == generation and not marker['paused']:
        try:
            runtime.persist_pause('independent_test_timeout')
        finally:
            runtime.detached_finalizer(uid)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--serve', action='store_true')
    group.add_argument('--finalize-stop', type=int, metavar='UID')
    group.add_argument('--rollback', type=float, metavar='DEADLINE')
    parser.add_argument('--generation')
    parser.add_argument('--uid', type=int)
    options = parser.parse_args()
    require_root()
    handler = RotatingFileHandler(core.STATE_DIR / 'service.log', maxBytes=1048576, backupCount=1)
    handler.setFormatter(logging.Formatter('%(asctime)s %(levelname)s %(message)s'))
    logging.getLogger().addHandler(handler)
    logging.getLogger().setLevel(logging.INFO)
    if options.serve:
        serve()
    elif options.finalize_stop is not None:
        time.sleep(0.75)  # The GUI can release its event tap and presentation mode first.
        runtime.stop_jobs(options.finalize_stop)
    else:
        if options.generation is None or options.uid is None:
            parser.error('--rollback requires --generation and --uid')
        rollback(options.rollback, options.generation, options.uid)


if __name__ == '__main__':
    main()
