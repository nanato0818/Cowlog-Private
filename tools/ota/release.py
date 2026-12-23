"""Cowlog OTA provisioning and immutable release publishing. AWS_PROFILE selects the account."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import subprocess

ROOT = Path(__file__).resolve().parents[2]
KEYDIR = Path.home() / '.cowlog-ota'
KEY = KEYDIR / 'signing.pem'


def command(*args, data=None):
    return subprocess.check_output(list(map(str, args)), input=data)


def aws(*args):
    return command('aws', *args, '--output', 'json')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--stack', default='cowlog-dev')
    sub = p.add_subparsers(dest='action', required=True)
    init = sub.add_parser('prepare')
    init.add_argument('device')
    sub.add_parser('register').add_argument('device')
    publish = sub.add_parser('publish')
    publish.add_argument('device')
    publish.add_argument('version', type=int)
    publish.add_argument('binary', type=Path)
    args = p.parse_args()
    os.umask(0o077)
    KEYDIR.mkdir(mode=0o700, exist_ok=True)
    stack = json.loads(aws('cloudformation','describe-stacks','--stack-name',args.stack))['Stacks'][0]
    out = {o['OutputKey']:o['OutputValue'] for o in stack['Outputs']}
    item = {'pk':{'S':'FARM#'+out['FarmId']}}
    if args.action in ('register','prepare'):
        if not re.fullmatch(r'(collar|gateway)-[0-9A-F]{12}',args.device):
            p.error('invalid device')
        role = args.device.split('-')[0]
        credential = KEYDIR / args.device
        if args.action == 'prepare':
            if not KEY.exists():
                with KEY.open('xb') as f:
                    f.write(command('openssl','ecparam','-name','prime256v1','-genkey','-noout'))
            if not credential.exists():
                with credential.open('x') as f:
                    f.write(secrets.token_hex(32))
            public = command('openssl','ec','-in',KEY,'-pubout').decode()
            project = 'child' if role == 'collar' else 'parent'
            header = ROOT/'firmware/radio'/project/'include/ota_local.h'
            header.write_text('#pragma once\n'+''.join('static constexpr char '+name+'[]='+json.dumps(val)+';\n'
                for name,val in [('OTA_TOKEN',credential.read_text()),('OTA_API',out['ApiUrl'].rstrip('/')),('OTA_PUBLIC_KEY',public)]))
            return
        key = dict(item,sk={'S':'OTA#'+args.device})
        digest = hashlib.sha256(credential.read_bytes()).hexdigest()
        aws('dynamodb','update-item','--table-name',out['RegistryTable'],'--key',json.dumps(key),
            '--update-expression','SET token_hash=:t','--condition-expression',
            'attribute_not_exists(token_hash) OR token_hash=:t','--expression-attribute-values',
            json.dumps({':t':{'S':digest}}))
        return
    image = args.binary.read_bytes()
    if not re.fullmatch(r'(collar|gateway)-[0-9A-F]{12}',args.device):
        p.error('invalid device')
    role=args.device.split('-')[0]
    if (KEYDIR/args.device).read_bytes()+b'\0' not in image:
        p.error('binary was built for a different device credential')
    marker = f'COWLOG-IMAGE:{role}:{args.version}:END'.encode()
    if not 0 < args.version < 2**31 or marker+b'\0' not in image or image[:1]!=b'\xe9':
        p.error('binary role or embedded COWLOG_BUILD does not match')
    sha = hashlib.sha256(image).hexdigest()
    manifest = f'{role}\n{args.version}\n{len(image)}\n{sha}\n'.encode()
    sig = command('openssl','dgst','-sha256','-sign',KEY,data=manifest).hex()
    object_key=f'{args.device}/{args.version}/{sha}.bin'
    aws('s3api','put-object','--bucket',out['FirmwareBucketName'],'--key',object_key,'--body',args.binary)
    item.update(sk={'S':f'RELEASE#{args.device}#{args.version}'},sha256={'S':sha},
        signature={'S':sig},size={'N':str(len(image))},object_key={'S':object_key})
    aws('dynamodb','put-item','--table-name',out['RegistryTable'],'--item',json.dumps(item),
        '--condition-expression','attribute_not_exists(pk) OR sha256=:h',
        '--expression-attribute-values',json.dumps({':h':{'S':sha}}))


if __name__ == '__main__':
    main()
