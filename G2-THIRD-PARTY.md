# G2 Bluetooth third-party code

The four Swift files under App/G2 are derived from [Thepizzapie/OpenEvenSdk](https://github.com/Thepizzapie/OpenEvenSdk) at commit fa0522ea283744eaf345a788a9fee82a740afd08. Its README explicitly declares MIT licensing ("MIT. Use it, fork it, build on it."). The original source headers are retained. Upstream credits [i-soxi/even-g2-protocol](https://github.com/i-soxi/even-g2-protocol) and [Commute773/g2-kit-unofficial](https://github.com/Commute773/g2-kit-unofficial) for the documented protocol. See upstream PROTOCOL.md for additional attribution.

MIT License notice for the OpenEvenSdk-derived files; copyright belongs to the respective upstream authors and contributors.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

Slides changes: embedded transport directly, no HTTP server, no microphone or firmware features; restricted G2 discovery, stopped scanning on disconnect, suppressed raw protocol logging, and exposed image transfer result. Direct BLE support remains experimental and must be tested with actual glasses. The upstream repository did not include a separate LICENSE file at the pinned revision; its README contains the MIT declaration.
