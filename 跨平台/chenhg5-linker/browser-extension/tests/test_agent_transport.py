import concurrent.futures
import importlib.util
import json
import os
from pathlib import Path
import select
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

NATIVE=Path(__file__).parents[1]/"native"
sys.path.insert(0,str(NATIVE))
from agent_common import AgentError, profiles, request, runtime_dir

ID="p_"+"a"*32
ORIGIN="chrome-extension://test-extension/"


class AgentTransportTests(unittest.TestCase):
    def setUp(self):
        self.temporary=tempfile.TemporaryDirectory(prefix="ll-agent-",dir="/tmp")
        self.root=Path(self.temporary.name)
        self.native=self.root/"native";self.native.mkdir()
        for name in ("agent_host.py","agent_common.py","agent_cli.py","agent-schema.json"):
            shutil.copy2(NATIVE/name,self.native/name)
        shutil.copy2(Path(__file__).parents[1]/"docs/AGENT.md",self.native/"AGENT.md")
        self.config={"origin":ORIGIN,"agent_run_dir":str(self.root/"run")}
        (self.native/"config.json").write_text(json.dumps(self.config))
        self.process=None

    def tearDown(self):
        if self.process:
            if self.process.poll() is None:
                self.process.stdin.close()
                try:
                    self.process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self.process.kill();self.process.wait(timeout=5)
                    raise
            self.process.stdout.close();self.process.stderr.close()
        self.temporary.cleanup()

    def send(self,value):
        body=json.dumps(value).encode();self.process.stdin.write(struct.pack('<I',len(body))+body);self.process.stdin.flush()

    def receive(self):
        ready,_,_=select.select([self.process.stdout],[],[],5)
        self.assertTrue(ready,'native response timeout')
        header=self.process.stdout.read(4);self.assertEqual(len(header),4)
        return json.loads(self.process.stdout.read(struct.unpack('<I',header)[0]))

    def start(self):
        self.process=subprocess.Popen([sys.executable,str(self.native/"agent_host.py"),ORIGIN],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
        self.send({"kind":"agentHello","profile":{"id":ID,"label":"Synthetic Profile","version":"test"}})
        self.assertEqual(self.receive()["kind"],"agentReady")
        return Path(self.config['agent_run_dir'])

    def test_private_socket_roundtrip_and_cleanup(self):
        root=self.start()
        self.assertEqual(root.stat().st_mode & 0o777,0o700)
        self.assertEqual((root/(ID+'.sock')).stat().st_mode & 0o777,0o600)
        self.assertEqual(profiles(root),[{"id":ID,"label":"Synthetic Profile","version":"test"}])
        with concurrent.futures.ThreadPoolExecutor() as pool:
            future=pool.submit(request,root,ID,{"version":1,"method":"profile.get","params":{},"apply":False})
            message=self.receive();self.assertEqual(message['kind'],'agentRequest')
            self.send({"kind":"agentResult","id":message['id'],"result":{"ok":True,"data":{"public":"only"}}})
            self.assertEqual(future.result(timeout=5),{"ok":True,"data":{"public":"only"}})
        self.process.stdin.close();self.process.wait(timeout=5)
        self.assertFalse((root/(ID+'.sock')).exists());self.assertFalse((root/(ID+'.json')).exists())

    def test_unsupported_and_malformed_methods_are_rejected_before_browser_dispatch(self):
        root=self.start()
        for method in ['shell',[],None]:
            result=request(root,ID,{"version":1,"method":method})
            self.assertEqual(result['error']['code'],'UNSUPPORTED_METHOD')
        result=request(root,ID,{"version":1,"method":"profile.get","params":{},"extra":"no"})
        self.assertEqual(result['error']['code'],'INVALID_REQUEST')

    def test_cli_docs_schema_and_required_profile_are_available_without_a_browser(self):
        cli=[sys.executable,str(self.native/'agent_cli.py')]
        guide=subprocess.run(cli+['guide'],capture_output=True,text=True,check=True).stdout
        self.assertIn('--apply',guide);self.assertIn('off by default',guide)
        schema=json.loads(subprocess.run(cli+['schema'],capture_output=True,text=True,check=True).stdout)
        self.assertIn('profile.activate',schema['methods'])
        p=subprocess.run(cli+['status'],capture_output=True,text=True)
        self.assertNotEqual(p.returncode,0);self.assertEqual(json.loads(p.stdout)['error']['code'],'PROFILE_REQUIRED')
        p=subprocess.run(cli+['status','--profile',ID],capture_output=True,text=True)
        self.assertEqual(p.returncode,6);self.assertEqual(json.loads(p.stdout)['error']['code'],'PROFILE_OFFLINE')

    def test_runtime_rejects_public_directories_and_symlinks(self):
        public=self.root/'public';public.mkdir(mode=0o755)
        with self.assertRaises(AgentError):runtime_dir({'agent_run_dir':str(public)})
        private=self.root/'private';private.mkdir(mode=0o700)
        link=self.root/'link';link.symlink_to(private,target_is_directory=True)
        with self.assertRaises(AgentError):runtime_dir({'agent_run_dir':str(link)})

    def test_wrong_extension_origin_never_opens_an_endpoint(self):
        p=subprocess.run([sys.executable,str(self.native/'agent_host.py'),'chrome-extension://untrusted/'],input=b'',capture_output=True,timeout=5)
        self.assertEqual(p.returncode,0);self.assertEqual(p.stdout,b'')
        self.assertFalse((self.root/'run').exists())

    def test_browser_disconnect_reports_unknown_write_outcome(self):
        root=self.start()
        with concurrent.futures.ThreadPoolExecutor() as pool:
            future=pool.submit(request,root,ID,{"version":1,"method":"profile.restore","params":{},"apply":True})
            self.assertEqual(self.receive()['kind'],'agentRequest')
            self.process.stdin.close();self.process.wait(timeout=5)
            self.assertEqual(future.result(timeout=5)['error']['code'],'OUTCOME_UNKNOWN')


if __name__=='__main__':unittest.main()
