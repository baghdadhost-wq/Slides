"""Verify the actual sender's description parsing and SOAP exchange."""
from http.server import BaseHTTPRequestHandler, HTTPServer
import socket
import subprocess
import sys
import threading
import xml.etree.ElementTree as ET

service = "urn:schemas-upnp-org:service:AVTransport:1"
actions = []
slides = []


class Receiver(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/desc/device.xml":
            return self.send_error(404)
        self.send_response(200)
        self.end_headers()
        self.wfile.write(f"""<root xmlns="urn:schemas-upnp-org:device-1-0"><device>
        <friendlyName>Test TV</friendlyName><serviceList><service><serviceType>{service}</serviceType>
        <controlURL>transport</controlURL></service></serviceList></device></root>""".encode())

    def do_POST(self):
        if self.path != "/desc/transport":
            return self.send_error(404)
        envelope = ET.fromstring(self.rfile.read(int(self.headers["Content-Length"])))
        action = envelope.find("{*}Body")[0]
        name = action.tag.split("}")[1]
        assert action.tag == "{" + service + "}" + name
        assert self.headers["SOAPAction"] == f'"{service}#{name}"'
        assert action.findtext("InstanceID") == "0"
        if name == "SetAVTransportURI":
            image = action.findtext("CurrentURI")
            item = ET.fromstring(action.findtext("CurrentURIMetaData")).find("{*}item")
            resource = item.find("{*}res")
            live = image.endswith("/live.ts")
            mime = "video/mpeg" if live else "image/jpeg"
            assert item.findtext("{*}class") == ("object.item.videoItem" if live else "object.item.imageItem.photo")
            assert resource.text == image and resource.attrib["protocolInfo"] == f"http-get:*:{mime}:*"
            assert resource.attrib.get("resolution") == (None if live else "1920x1080")
            slides.append(image)
        if name == "Play":
            assert action.findtext("Speed") == "1"
        actions.append(name)
        self.send_response(200)
        self.end_headers()


with HTTPServer(("127.0.0.1", 0), Receiver) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    location = f"http://127.0.0.1:{server.server_port}/desc/device.xml"
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as discovery:
        discovery.bind(("127.0.0.1", 0))
        def reply():
            query, sender = discovery.recvfrom(2048)
            assert b"M-SEARCH" in query and b"MediaRenderer:1" in query
            for url in [location + "/invalid", location, location]:
                discovery.sendto(f"HTTP/1.1 200 OK\r\nLOCATION: {url}\r\n\r\n".encode(), sender)
        threading.Thread(target=reply, daemon=True).start()
        subprocess.run([sys.argv[1], location, str(discovery.getsockname()[1])], check=True, timeout=25)
    server.shutdown()
assert actions == ["SetAVTransportURI", "Play"] * 3 + ["Stop"]
assert slides == [f"http://127.0.0.1/slide.jpg?v={revision}&test=1" for revision in [1, 2]] + ["http://127.0.0.1/live.ts"]
