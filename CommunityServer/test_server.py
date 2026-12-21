import http.client
import json
import threading
import unittest

from server import Reports, make_server


class Tests(unittest.TestCase):
    def test_counts(self):
        r = Reports()
        self.assertEqual(r.summary("192.0.2.1", b"1111", 0)["count"], 0)
        r.summary("192.0.2.1", b"1000", 1)
        self.assertEqual(r.summary("192.0.2.2", b"0001", 2)["count"], 0)
        self.assertEqual(r.summary("192.0.2.3", b"0101", 3), {"count": 3, "failures": [1,1,0,2]})
        self.assertEqual(r.summary("192.0.2.4", now=901)["count"], 0)
        with self.assertRaises(ValueError):
            r.summary("192.0.2.4", b"001A", 902)

    def test_local(self):
        with make_server(0) as server:
            thread = threading.Thread(target=server.serve_forever,daemon=True)
            thread.start()
            try:
                for method,body,status in [("POST",b"BAD!",400),("POST",b"0",400),("POST",b"1001",200),("GET",None,200)]:
                    conn = http.client.HTTPConnection(*server.server_address,timeout=4)
                    conn.request(method,"/v1/summary",body)
                    reply = conn.getresponse()
                    self.assertEqual(reply.status,status)
                    if status == 200:
                        self.assertEqual(json.load(reply)["count"],0)
                    conn.close()
            finally:
                server.shutdown()
                thread.join()


if __name__ == "__main__":
    unittest.main()
