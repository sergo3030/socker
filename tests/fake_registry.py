#!/usr/bin/env python3
"""A tiny fake Docker registry for the pull tests. No network, no Docker, only Python 3.

  fake_registry.py build DIR BASE_ROOTFS VICTIM_DIR
      Writes the files of a registry into DIR. BASE_ROOTFS is a folder (the tiny busybox
      image) that becomes the first layer of every image, so a pulled image can really run.
      VICTIM_DIR is a folder outside the registry that the "evil" image tries to reach.
  fake_registry.py serve DIR PORTFILE
      Serves DIR on 127.0.0.1 and writes the port number to PORTFILE. It answers 401 until
      the request carries the token from /token, like Docker Hub does. Every request is
      appended to DIR/requests.log.

Images (all under library/):
  tiny      one layer (the base). Tag: latest.
  multi     three layers, tags latest and 1.0. Layer 2 overrides /etc/greeting and adds
            /added.txt. Layer 3 deletes /gone.txt (a whiteout) and empties /old (an opaque
            whiteout), then adds /old/c.
  badblob   a manifest whose layer blob does not match its digest.
  badconfig the same for the config blob.
  baddigest an index whose manifest digest is not a sha256 digest (it is sha256:zzzz...).
  noplat    an index that has only a linux/s390x entry.
  evildots  layers with .. in the names of whiteouts and files, to reach outside the image folder.
  evilsym   a symlink to VICTIM_DIR in one layer, and a whiteout and a file through it in the next ones.
Every image with a platform has an amd64 and an arm64 manifest. The digest of each is in
DIR/expected/NAME.ARCH.
"""
import gzip
import hashlib
import http.server
import io
import json
import os
import sys
import tarfile

REPO = 'v2/library'
PATH_ENV = 'PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin'
LAYER_TYPE = 'application/vnd.oci.image.layer.v1.tar+gzip'
OCI_MANIFEST = 'application/vnd.oci.image.manifest.v1+json'
OCI_INDEX = 'application/vnd.oci.image.index.v1+json'


def sha256(data):
    return 'sha256:' + hashlib.sha256(data).hexdigest()


def tar_gz(entries, base_rootfs=None):
    """entries: ('file', name, text) | ('dir', name) | ('link', name, target)"""
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode='w') as tar:
        if base_rootfs:
            tar.add(base_rootfs, arcname='.')
        for entry in entries:
            kind, name = entry[0], entry[1]
            info = tarfile.TarInfo(name)
            info.mtime = 0
            if kind == 'file':
                data = entry[2].encode()
                info.size = len(data)
                info.mode = 0o644
                tar.addfile(info, io.BytesIO(data))
            elif kind == 'dir':
                info.type = tarfile.DIRTYPE
                info.mode = 0o755
                tar.addfile(info)
            elif kind == 'link':
                info.type = tarfile.SYMTYPE
                info.linkname = entry[2]
                tar.addfile(info)
            else:
                raise ValueError(kind)
    out = io.BytesIO()
    # mtime=0 and a fixed name keep the gzip bytes, and so the digest, the same every time
    with gzip.GzipFile(fileobj=out, mode='wb', mtime=0) as gz:
        gz.write(raw.getvalue())
    return out.getvalue()


class Builder:
    def __init__(self, out_dir):
        self.out = out_dir
        os.makedirs(os.path.join(out_dir, 'expected'), exist_ok=True)

    def write(self, rel, data):
        path = os.path.join(self.out, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'wb') as handle:
            handle.write(data)

    def blob(self, name, data):
        digest = sha256(data)
        self.write('%s/%s/blobs/%s' % (REPO, name, digest), data)
        return digest

    def platform_manifest(self, name, layers, arch, corrupt_first=False, corrupt_config=False):
        """layers: list of gzip bytes. Returns the digest of the manifest."""
        config = json.dumps({
            'architecture': arch, 'os': 'linux',
            'config': {'Cmd': ['/bin/sh'], 'Env': [PATH_ENV], 'WorkingDir': '/'},
            'rootfs': {'type': 'layers', 'diff_ids': []},
        }, sort_keys=True).encode()
        config_digest = self.blob(name, config)
        if corrupt_config:
            self.write('%s/%s/blobs/%s' % (REPO, name, config_digest), config + b' ')
        described = []
        for number, data in enumerate(layers):
            digest = sha256(data)
            if corrupt_first and number == 0:
                self.write('%s/%s/blobs/%s' % (REPO, name, digest), data[:-5] + b'XXXXX')
            else:
                self.write('%s/%s/blobs/%s' % (REPO, name, digest), data)
            described.append({'mediaType': LAYER_TYPE, 'size': len(data), 'digest': digest})
        manifest = json.dumps({
            'schemaVersion': 2, 'mediaType': OCI_MANIFEST,
            'config': {'mediaType': 'application/vnd.oci.image.config.v1+json',
                       'size': len(config), 'digest': config_digest},
            'layers': described,
        }, sort_keys=True).encode()
        digest = sha256(manifest)
        self.write('%s/%s/manifests/%s' % (REPO, name, digest), manifest)
        return digest

    def single(self, name, layers, arch):
        """A tag that points straight at one image manifest, with no index around it."""
        digest = self.platform_manifest(name, layers, arch)
        with open(os.path.join(self.out, '%s/%s/manifests/%s' % (REPO, name, digest)), 'rb') as handle:
            self.write('%s/%s/manifests/latest' % (REPO, name), handle.read())

    def image(self, name, layers, tags, corrupt_first=False, corrupt_config=False):
        entries = []
        for arch in ('amd64', 'arm64'):
            digest = self.platform_manifest(name, layers, arch, corrupt_first, corrupt_config)
            self.write('expected/%s.%s' % (name, arch), (digest + '\n').encode())
            entries.append({'mediaType': OCI_MANIFEST, 'digest': digest, 'size': 1,
                            'platform': {'os': 'linux', 'architecture': arch}})
        index = json.dumps({'schemaVersion': 2, 'mediaType': OCI_INDEX, 'manifests': entries},
                           sort_keys=True).encode()
        for tag in tags:
            self.write('%s/%s/manifests/%s' % (REPO, name, tag), index)


def build(out_dir, base_rootfs, victim_dir):
    b = Builder(out_dir)
    base = tar_gz([('file', './etc/pulled', 'tiny pulled\n')], base_rootfs)
    b.image('tiny', [base], ['latest'])

    layer1 = tar_gz([
        ('file', './etc/greeting', 'from layer 1\n'),
        ('file', './gone.txt', 'will be deleted\n'),
        ('file', './keep.txt', 'kept\n'),
        ('dir', './old'),
        ('file', './old/a', 'a\n'),
        ('file', './old/b', 'b\n'),
    ], base_rootfs)
    layer2 = tar_gz([
        ('file', './etc/greeting', 'from layer 2\n'),
        ('file', './added.txt', 'added\n'),
    ])
    layer3 = tar_gz([
        ('file', './.wh.gone.txt', ''),
        ('file', './old/.wh..wh..opq', ''),
        ('file', './old/c', 'c\n'),
    ])
    b.image('multi', [layer1, layer2, layer3], ['latest', '1.0'])

    # whiteouts of names that tar lists with escapes unless it is told not to
    b.image('whquote', [
        tar_gz([('file', './etc/kept', 'kept\n'), ('file', './etc/a\\b', 'x\n'),
                ('file', './etc/caf\u00e9', 'x\n')], base_rootfs),
        tar_gz([('file', './etc/.wh.a\\b', ''), ('file', './etc/.wh.caf\u00e9', '')]),
    ], ['latest'])

    # tags that point straight at one image manifest: one for each machine the tests run on, and one for none
    for arch in ('amd64', 'arm64', 's390x'):
        b.single('single-' + arch, [tar_gz([('file', './etc/single', arch + '\n')], base_rootfs)], arch)

    b.image('badblob', [tar_gz([('file', './etc/x', 'x\n')], base_rootfs)], ['latest'], corrupt_first=True)

    b.image('badconfig', [tar_gz([('file', './etc/x', 'x\n')], base_rootfs)], ['latest'], corrupt_config=True)

    # an index whose manifest digest is not a sha256 digest: it must never be put into a URL
    b.write('%s/baddigest/manifests/latest' % REPO, json.dumps({
        'schemaVersion': 2, 'mediaType': OCI_INDEX,
        'manifests': [{'mediaType': OCI_MANIFEST, 'digest': 'sha256:' + 'z' * 64, 'size': 1,
                       'platform': {'os': 'linux', 'architecture': arch}} for arch in ('amd64', 'arm64')],
    }, sort_keys=True).encode())

    # an index with no linux/amd64 and no linux/arm64 entry
    manifest_digest = b.platform_manifest('noplat', [tar_gz([('file', './etc/x', 'x\n')])], 's390x')
    b.write('%s/noplat/manifests/latest' % REPO, json.dumps({
        'schemaVersion': 2, 'mediaType': OCI_INDEX,
        'manifests': [{'mediaType': OCI_MANIFEST, 'digest': manifest_digest, 'size': 1,
                       'platform': {'os': 'linux', 'architecture': 's390x'}}],
    }, sort_keys=True).encode())

    # each layer is a separate image layer, so the first one is applied before the bad ones are seen
    b.image('evildots', [
        tar_gz([], base_rootfs),
        tar_gz([('file', '../.wh.victim', ''), ('file', '../../.wh.victim', ''),
                ('file', '../../../.wh.victim', ''), ('file', '../../../../.wh.victim', '')]),
        tar_gz([('file', '../escape.txt', 'escaped\n'), ('file', '../../escape.txt', 'escaped\n'),
                ('file', '../../../escape.txt', 'escaped\n')]),
    ], ['latest'])
    b.image('evilsym', [
        tar_gz([('link', './link', victim_dir)], base_rootfs),
        tar_gz([('file', './link/.wh.secret', '')]),
        tar_gz([('file', './link/dropped.txt', 'dropped\n')]),
    ], ['latest'])


class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        with open(os.path.join(self.directory, 'requests.log'), 'a') as log:
            log.write('GET %s\n' % self.path)
        if self.path.startswith('/token'):
            body = json.dumps({'token': 'test-token'}).encode()
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.headers.get('Authorization') != 'Bearer test-token':
            self.send_response(401)
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        super().do_GET()


def serve(directory, port_file):
    handler = lambda *args, **kwargs: Handler(*args, directory=directory, **kwargs)
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), handler)
    with open(port_file + '.tmp', 'w') as handle:
        handle.write(str(server.server_address[1]))
    os.rename(port_file + '.tmp', port_file)
    server.serve_forever()


if __name__ == '__main__':
    if sys.argv[1] == 'build':
        build(sys.argv[2], sys.argv[3], sys.argv[4])
    elif sys.argv[1] == 'serve':
        serve(sys.argv[2], sys.argv[3])
    else:
        sys.exit('usage: fake_registry.py build|serve ...')
