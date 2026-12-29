import Foundation
#if canImport(PDFKit)
import PDFKit
import AppKit
#endif

let receipt = """
BA 286   San Francisco (SFO) → London (LHR)
Dec 31, 2027  8:30 PM   3:15 PM +1
Operated by Example Airlines AA 123
BA456  LHR to CDG   01 Jan 2028 17:30 19:45
"""
let legs = Booking.parse(receipt)
precondition(legs.count == 2)
let first = legs[0].flight
precondition(first.number == "BA286" && first.callsign == nil && first.origin == "SFO")
precondition(first.departure == ISO8601DateFormatter().date(from:"2028-01-01T04:30:00Z"))
precondition(first.duration == 38_700 && legs[0].warning == nil)
precondition(legs[1].flight.duration == 4500)
precondition(Booking.parse(receipt+"\n"+receipt).count == 2)
precondition(Booking.parse("6E 512 DEL-BOM 2027-07-05 23:30 01:30").first?.warning != nil)
precondition(Booking.parse("2027-07-05 UA41 JFK → LAX 08:15 11:45").first?.flight.duration == 23400)
precondition(Booking.parse("JFK → LAX UA41 2027-07-05 08:15 11:45\nLAX → HND UA39 2027-07-05 13:00 17:00 (+1)").map(\.flight.origin) == ["JFK","LAX"])
precondition(Booking.parse("AI102 DEL JFK 15/03/2027 01:30 15/03/2027 07:30").count == 1)
for bad in ["02/03/2027", "Feb 29, 2027", "2027-03-14", "June 5"] {
    precondition(Booking.parse("UA42 JFK-LAX \(bad) 02:30 06:00").isEmpty)
}
precondition(Booking.parse("UA42 JFK-LAX 2027-11-07 01:30 06:00").isEmpty)
precondition(Booking.parse("UA42 XXX-LAX 2027-07-05 12:30 15:30").isEmpty)
let email = """
Subject: Example
Content-Type: multipart/alternative;
 boundary="test"

--test
Content-Type: text/plain

View online
--test
Content-Type: text/html
Content-Transfer-Encoding: quoted-printable

<p>UA=2041</p><b>JFK</b>&nbsp;to LAX 2027-07-05 08:=
15 11:45
--test--
"""
precondition(Receipt.read(Data(email.utf8)).first?.flight.number == "UA41")
let encoded = "Content-Transfer-Encoding: base64\n\n" + Data(receipt.utf8).base64EncodedString()
precondition(Receipt.read(Data(encoded.utf8)).count == 2)
#if canImport(PDFKit)
let pdf = NSMutableData()
var page = CGRect(x:0,y:0,width:600,height:600)
let context = CGContext(consumer:CGDataConsumer(data:pdf)!,mediaBox:&page,nil)!
context.beginPDFPage(nil)
NSGraphicsContext.current = NSGraphicsContext(cgContext:context,flipped:false)
(receipt as NSString).draw(at:CGPoint(x:20,y:200),withAttributes:[.font:NSFont.systemFont(ofSize:12)])
context.endPDFPage()
context.closePDF()
precondition(Receipt.read(pdf as Data).count == 2)
#endif
print("Booking checks passed")
