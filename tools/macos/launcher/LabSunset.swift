import SwiftUI
import AppKit

let dusk = Color(red:0.074, green:0.052, blue:0.128)
let rose = Color(red:1, green:0.49, blue:0.69)
let peach = Color(red:1, green:0.76, blue:0.52)
let sunset = LinearGradient(colors:[peach,rose],startPoint:.topLeading,endPoint:.bottomTrailing)
let lagoon = Color(red:0.4,green:0.93,blue:0.86)

struct SunsetMark: View {
    var body: some View {
        Canvas { c, size in
            let rect = CGRect(origin:.zero,size:size)
            c.clip(to:Path(ellipseIn:rect))
            for (y,h) in [(0.0,0.43),(0.48,0.12),(0.66,0.09),(0.81,0.065),(0.935,0.045)] {
                let band = CGRect(x:0,y:y*size.height,width:size.width,height:h*size.height)
                c.fill(Path(band),with:.linearGradient(Gradient(colors:[peach,rose,.purple]),
                    startPoint:.zero,endPoint:CGPoint(x:0,y:size.height)))
            }
        }.frame(width:32,height:32).accessibilityHidden(true)
    }
}

private struct CoverPanel: Shape {
    func path(in r:CGRect) -> Path {
        var path = Path()
        path.move(to:.zero)
        path.addLine(to:CGPoint(x:r.width*0.607,y:0))
        path.addLine(to:CGPoint(x:r.width*0.494,y:r.height))
        path.addLine(to:CGPoint(x:0,y:r.height))
        path.closeSubpath()
        return path
    }
}

struct SunsetBanner: View {
    let shortcut:String
    let action:() -> Void
    private static let cover = Bundle.main.url(forResource:"Cover",withExtension:"jpg").flatMap { NSImage(contentsOf:$0) }
    private static let art = Bundle.main.url(forResource:"Sunset",withExtension:"jpg").flatMap { NSImage(contentsOf:$0) }
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let side = max(w,h*2.0)
            ZStack(alignment:.leading) {
                dusk
                if let cover = Self.cover {
                    // Align the portrait panel within the supplied landscape cover.
                    Image(nsImage:cover).resizable().frame(width:side*2.09,height:side*2.09*9/16)
                        .position(x:w+side*0.072,y:side*0.55).accessibilityHidden(true)
                } else if let image = Self.art {
                    Image(nsImage:image).resizable().frame(width:side,height:side)
                        .position(x:w-side/2,y:side*0.125).accessibilityHidden(true)
                }
                CoverPanel().fill(sunset).offset(x:5)
                CoverPanel().fill(dusk).offset(x:2)
                ZStack {
                    dusk
                    if let image = Self.art {
                        Image(nsImage:image).resizable().frame(width:side*1.88,height:side*1.88)
                            .position(x:side*0.94,y:side*0.078).accessibilityHidden(true)
                    }
                    LinearGradient(colors:[dusk.opacity(0.91),dusk.opacity(0.65),rose.opacity(0.12)],
                                   startPoint:.bottomLeading,endPoint:UnitPoint(x:0.72,y:0))
                }.clipShape(CoverPanel())
                VStack(alignment:.leading,spacing:10) {
                    Text("SERIES S   /   NATIVE METAL").font(.system(size:10,weight:.heavy))
                        .tracking(1.7).foregroundStyle(peach)
                    VStack(alignment:.leading,spacing:-6) {
                        Text("GRAND THEFT")
                        HStack(spacing:8) { Text("AUTO"); Text("VI").foregroundStyle(sunset) }
                    }.font(.system(size:min(52,w*0.066),weight:.black).width(.condensed).italic())
                        .foregroundStyle(.white).shadow(color:dusk.opacity(0.4),radius:3,y:3)
                        .accessibilityElement(children:.ignore).accessibilityLabel("Grand Theft Auto VI")
                    Button(action:action) {
                        HStack(spacing:6) {
                            Text(shortcut)
                            Image(systemName:"arrow.up.right").font(.caption.bold())
                        }.font(.system(size:12,weight:.semibold)).padding(.horizontal,13).padding(.vertical,8)
                            .background(dusk.opacity(0.55),in:Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.32)))
                    }.buttonStyle(.plain)
                }.padding(.leading,24)
            }.frame(width:w,height:h).clipped()
        }.aspectRatio(2.85,contentMode:.fit).frame(maxWidth:.infinity)
    }
}
