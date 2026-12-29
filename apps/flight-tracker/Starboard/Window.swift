import SwiftUI

extension Color {
    init(hex: Int) {
        self.init(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
                  blue: Double(hex & 255) / 255)
    }
}

extension View {
    func printed(_ light: Light, stock: Bool = false) -> some View {
        compositingGroup()
            .colorEffect(ShaderLibrary.cabinPrint(.boundingRect, .color(light.wall), .color(light.ink),
                                                   .float(Float(light.index)), .float(Float(light.next)),
                                                   .float(Float(light.blend)), .float(stock ? 1 : 0)))
    }
}

struct Light {
    let index: Int
    let next: Int
    let blend: Double
    let progress: Double

    init(_ progress: Double) {
        self.progress = progress
        let stops = [0.0, 0.045, 0.18, 0.34, 0.49, 0.73, 0.88, 0.978]
        index = stops.lastIndex { progress >= $0 } ?? 0
        next = min(index+1, stops.count-1)
        let t = min(1, max(0, 1+(progress-stops[next])/0.032))
        blend = next == index ? 0 : t*t*(3-2*t)
    }

    func tint(_ palette: [Int]) -> Color {
        Color(hex: palette[index]).mix(with: Color(hex: palette[next]), by: blend)
    }

    var wall: Color { tint([0xb2c9c1,0xffd467,0xf4c8a7,0xff9d59,0x192e55,0xffb7a7,0xd2efd1,0xbcd7e8]) }
    var dark: Bool { (blend < 0.5 ? index : next) == 4 }
    var ink: Color { dark ? Color(hex: 0xffedc2) : Color(hex: 0x142338) }
}

private enum Artwork {
    static func image(_ scene: Int) -> CGImage {
        let w = 880, h = 1080
        var data = Data(count: w*h*4)
        data.withUnsafeMutableBytes { bytes in
            paintLandscape(bytes.bindMemory(to: UInt8.self).baseAddress, Int32(w), Int32(h), Int32(scene))
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w*4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: .init(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)!
    }
}

private struct Wing: View {
    let light: Light

    var body: some View {
        let top = light.tint([0xbacbc7,0xfffefa,0xfef7e6,0xc93936,0x46668f,0xffbc9c,0xcdf3fb,0xfff1cd])
        let base = light.tint([0x62787f,0xaacdee,0x59919a,0x451332,0x172f56,0x272449,0x17456a,0xe4be89])
        let shadow = light.tint([0x233544,0x204674,0x193846,0x2b1026,0x080f20,0x15172c,0x0a2d44,0x243456])
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width/360, y: size.height/450)
            func shape(_ points: [(Double,Double)]) -> Path {
                Path { path in
                    path.move(to: CGPoint(x: points[0].0,y: points[0].1))
                    for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.0,y: point.1)) }
                }
            }
            func line(_ points: [(Double,Double)], _ color: Color, _ width: Double) {
                ctx.stroke(shape(points), with: .color(color), lineWidth: width)
            }
            func fairing(_ x: Double, _ y: Double, _ length: Double) {
                var path = Path()
                path.move(to: CGPoint(x:x,y:y))
                path.addQuadCurve(to: CGPoint(x:x+length,y:y+length*0.14),
                                  control: CGPoint(x:x+length*0.28,y:y-length*0.28))
                path.addQuadCurve(to: CGPoint(x:x,y:y),control: CGPoint(x:x+length*0.38,y:y+length*0.17))
                ctx.fill(path,with:.color(shadow))
            }
            let wing = shape([(92,213),(113,212),(365,262),(365,339),(115,225)])
            ctx.fill(wing,with:.linearGradient(Gradient(colors:[top,base,base,shadow]),
                                              startPoint: CGPoint(x:210,y:231),endPoint: CGPoint(x:198,y:286)))
            line([(95,214),(113,212),(365,262)],top,1.6)
            line([(119,224),(365,316)],shadow.opacity(0.58),0.8)
            line([(134,229),(365,313)],top.opacity(0.46),0.6)
            line([(139,220),(365,269)],shadow.opacity(0.4),0.45)
            for x in stride(from: 160.0, through: 358, by: 45) {
                line([(x,220+(x-139)*0.217),(x-14,224+(x-133)*0.374)],shadow.opacity(0.4),0.6)
            }
            fairing(114,231,28)
            fairing(156,251,45)
            fairing(216,282,66)
            fairing(304,324,86)
            let fin = shape([(92,214),(76,173),(85,174),(115,213),(111,216)])
            let finTip = light.tint([0xff5840,0xff5840,0xff5840,0x410d26,0xff5840,0x331b36,0xff5840,0xff5840])
            ctx.fill(fin,with:.linearGradient(Gradient(colors:[finTip,Color(hex:0x9f1028),shadow]),
                                             startPoint:CGPoint(x:85,y:174),endPoint:CGPoint(x:97,y:217)))
            line([(77,173),(85,174),(110,206)],top.opacity(0.66),0.8)
            line([(85,194),(101,200)],top.opacity(0.8),2)
            ctx.fill(Path(ellipseIn: CGRect(x:90,y:211,width:4,height:3)),with:.color(.white))
        }
    }
}

private struct Rain: View {
    var body: some View {
        Canvas { context, size in
            for i in 1...230 {
                let x = size.width * Double((i*137)%239)/239
                let y = size.height * Double((i*i*61)%251)/251
                let r = 1.4 + 7*pow(Double((i*23)%67)/67,3)
                let drop = Path(ellipseIn: CGRect(x:x,y:y,width:r*1.78,height:r*2))
                context.fill(drop, with:.linearGradient(Gradient(colors:[.black.opacity(0.49),.clear,.white.opacity(0.65)]),
                                                        startPoint:CGPoint(x:x,y:y),endPoint:CGPoint(x:x,y:y+2*r)))
                context.stroke(drop,with:.color(.black.opacity(0.29)),lineWidth:1.1)
                context.fill(Path(ellipseIn:CGRect(x:x+r*0.32,y:y+r*0.32,width:r*0.45,height:r*0.35)),
                             with:.color(.white.opacity(0.76)))
            }
        }
        .drawingGroup()
    }
}

struct CabinWindow: View {
    let light: Light
    let reset: () -> Void
    @State private var scenes: [Int: CGImage] = [:]
    @State private var closed = false
    @GestureState private var pull = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let radius = geo.size.width*0.33
            let pane = RoundedRectangle(cornerRadius: radius, style:.continuous)
            ZStack {
                pane.fill(.linearGradient(colors:[.black.opacity(0.36),.clear,.white.opacity(0.35)],
                                          startPoint:.top,endPoint:.bottom))
                    .overlay(pane.stroke(.white.opacity(0.52),lineWidth:1))
                    .shadow(color:.black.opacity(0.15),radius:3,y:2)
                    .printed(light)
                ZStack {
                    scenery
                        .compositingGroup()
                        .layerEffect(ShaderLibrary.newsprint(.float(Float(light.index)), .float(Float(light.next)),
                                                            .float(Float(light.blend))),
                                     maxSampleOffset: CGSize(width:2,height:2))
                    shutter(height: geo.size.height-40)
                }
                .clipShape(pane)
                .overlay(pane.strokeBorder(.black.opacity(0.72),lineWidth:3))
                .overlay(pane.strokeBorder(.black.opacity(0.7),lineWidth:9).blur(radius:7).clipShape(pane))
                .overlay(pane.strokeBorder(.linearGradient(colors:[.black.opacity(0.5),.white.opacity(0.4)],
                                                            startPoint:.top,endPoint:.bottom),lineWidth:1))
                .padding(18)
            }
        }
        .task {
            for scene in [light.index] + Array(0...7) where scenes[scene] == nil {
                scenes[scene] = await Task.detached { Artwork.image(scene) }.value
            }
        }
        .sensoryFeedback(.impact(weight:.medium),trigger:closed)
    }

    private var scenery: some View {
        TimelineView(.animation(minimumInterval:1/24,paused:closed || reduceMotion)) { tick in
            let t = tick.date.timeIntervalSinceReferenceDate
            ZStack {
                Color(hex:0x8bb6c0)
                ForEach([0,1],id:\.self) { layer in
                    let index = layer == 0 ? light.index : light.next
                    if let image = scenes[index] ?? scenes.values.first {
                        Image(decorative:image,scale:1)
                            .resizable()
                            .scaleEffect(1.14)
                            .offset(x:reduceMotion ? 0 : 14*sin(9*light.progress + t*0.09))
                            .opacity(layer == 0 ? 1 : light.blend)
                    }
                }
                Wing(light:light).offset(y:-25 + (reduceMotion ? 0 : 0.8*sin(t*1.6)))
                if light.index == 0 { Rain().opacity(1-light.blend) }
                LinearGradient(colors:[.white.opacity(0.13),.clear,.clear,.black.opacity(0.12)],
                               startPoint:.topLeading,endPoint:.bottomTrailing)
            }
        }
    }

    private func shutter(height: Double) -> some View {
        let travel = height-32
        let y = min(0,max(-travel,(closed ? 0 : -travel) + pull))
        return ZStack(alignment:.bottom) {
            light.wall
            LinearGradient(colors:[.black.opacity(0.17),.clear,.white.opacity(0.18),.black.opacity(0.12)],
                           startPoint:.leading,endPoint:.trailing)
            VStack(spacing:0) {
                ForEach(0..<24,id:\.self) { _ in
                    Spacer()
                    Rectangle().fill(.black.opacity(0.12)).frame(height:1)
                    Rectangle().fill(.white.opacity(0.4)).frame(height:1)
                }
            }.padding(.bottom,31)
            Capsule().fill(.black.opacity(0.42)).frame(width:52,height:5)
                .shadow(color:.white.opacity(0.72),radius:0,y:1).padding(.bottom,12)
        }
        .shadow(color:.black.opacity(0.42),radius:5,y:4)
        .printed(light)
        .offset(y:y)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance:0)
            .updating($pull) { value, state, _ in state = value.translation.height }
            .onEnded { value in
                let delta = value.predictedEndTranslation.height
                let tap = abs(value.translation.height) < 5
                setShade(tap ? !closed : delta > (closed ? -travel*0.4 : travel*0.4))
            })
        .accessibilityElement()
        .accessibilityLabel(closed ? "Open shade" : "Close shade")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { setShade(!closed) }
    }

    private func setShade(_ down: Bool) {
        withAnimation(reduceMotion ? nil : .snappy(duration:0.38)) {
            closed = down
        } completion: {
            if down && closed { reset() }
        }
    }
}
