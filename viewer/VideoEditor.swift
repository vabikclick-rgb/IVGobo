import AppKit
import SwiftUI

@MainActor
final class VideoEditorPanel: ProductPanel {
    init() { super.init("Video Editor", VideoEditorView()) }
}

private struct VideoEditorView: View {
    private let cyan = Color(red:0.36,green:0.82,blue:0.98)
    private let violet = Color(red:0.61,green:0.51,blue:1)

    private var timeline: some View {
        Canvas { context, size in
            let w = size.width
            for i in 0...40 {
                let h:CGFloat = i.isMultiple(of:5) ? 6 : 3
                context.fill(Path(CGRect(x:w*CGFloat(i)/40,y:10-h,width:1,height:h)),with:.color(.white.opacity(0.35)))
            }
            func clip(_ start:CGFloat, _ end:CGFloat, _ y:CGFloat, _ tint:Color) {
                let rect=CGRect(x:w*start,y:y,width:w*(end-start)-3,height:18)
                let shape=Path(roundedRect:rect,cornerRadius:3)
                context.fill(shape,with:.linearGradient(Gradient(colors:[tint.opacity(0.64),tint.opacity(0.22)]),
                    startPoint:rect.origin,endPoint:CGPoint(x:rect.maxX,y:y)))
                context.stroke(shape,with:.color(tint.opacity(0.72)),lineWidth:0.7)
            }
            clip(0.13,0.39,17,violet)
            clip(0.51,0.85,17,violet)
            clip(0.01,0.26,38,cyan)
            clip(0.26,0.61,38,cyan)
            clip(0.61,0.95,38,cyan)
            var waveform=Path()
            for i in 0..<120 {
                let x=CGFloat(i)
                let h=1+abs(sin(x*0.27)*cos(x*0.12)*sin(x*1.7))*8
                waveform.move(to:CGPoint(x:w*0.01+x*w*0.0078,y:69-h))
                waveform.addLine(to:CGPoint(x:w*0.01+x*w*0.0078,y:69+h))
            }
            context.stroke(waveform,with:.color(.mint),lineWidth:1.5)
            let x=w*0.55
            var marker=Path()
            marker.move(to:CGPoint(x:x-5,y:1))
            marker.addLine(to:CGPoint(x:x+5,y:1))
            marker.addLine(to:CGPoint(x:x,y:10))
            marker.closeSubpath()
            marker.addRect(CGRect(x:x-0.65,y:6,width:1.3,height:76))
            context.fill(marker,with:.color(.white))
        }.frame(height:84).accessibilityHidden(true)
    }

    private func feature(_ symbol:String, _ heading:String, _ copy:String) -> some View {
        HStack(alignment:.top,spacing:12) {
            Image(systemName:symbol).font(.system(size:15,weight:.medium))
                .foregroundStyle(cyan).frame(width:28,height:28)
                .background(cyan.opacity(0.09),in:RoundedRectangle(cornerRadius:7))
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                Text(heading).font(.system(size:14,weight:.semibold))
                Text(copy).font(.system(size:13)).foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal:false,vertical:true)
            }
        }.accessibilityElement(children:.combine)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            timeline.padding(.vertical,12)
            Text("IVEDITOR").font(.system(size:30,weight:.bold,design:.rounded))
            Text("Fast, lightweight professional editing for Mac and Windows")
                .font(.system(size:14,weight:.medium)).foregroundStyle(cyan).padding(.top,3)
            let available = (NSScreen.main?.visibleFrame.height ?? 800) - 330
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    feature("film", "Professional editing, from first cut to final mix",
                            "Trim takes in Footage Review and send your best shots to Selects. Sync multicam footage, nest sequences and mix dialogue, music and effects on separate tracks.")
                    feature("sparkles", "Hand the entire edit to your AI agent",
                            "Give Codex or Claude Code over 130 tools via MCP to pick takes, cut to music, grade shots and export the film. Or work in IVEDITOR’s chat with your OpenAI API key.")
                    feature("slider.horizontal.3", "Color grading and sound design",
                            "Develop Blackmagic RAW and apply built-in LUTs for Canon Log 2, Canon Log 3 and Sony S-Log3. Fine-tune color with wheels and RGB curves. Preview transitions with sound or choose effects from the sound library.")
                    feature("speedometer", "Speed ramps and stabilization",
                            "Control speed changes in the Speed Ramp panel. Smooth handheld shots automatically, track a point or stabilize with camera gyro data.")
                    feature("cube", "AI Motion Design and VFX",
                            "IVEDITOR has its own fully integrated AI Motion Design environment for both Mac and Windows. Create 2D and 3D animations, motion graphics, particle effects and interactive visuals with your AI agent using built-in libraries including Canvas, Three.js and Anime.js. IVEDITOR can create animations entirely on its own, while pairing it with IVGobo opens up even more creative possibilities and accelerates the production of high-end videos. Connect Blender through Python for advanced CGI, camera tracking and VFX.")
                    feature("waveform", "Edit speech and cut to the beat",
                            "Transcribe locally, cut from the transcript, remove pauses and generate subtitles. Clean up background noise and use Music Remix to fit an instrumental track to your edit.")
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,8).padding(.vertical,3)
            }.frame(height:available >= 540 ? 540 : min(356, max(160,available)))
             .padding(.top,16)
            Link(destination:ProductLinks.download) {
                HStack(spacing:8) {
                    Image(systemName:"arrow.down.to.line")
                    Text("Download").fontWeight(.semibold)
                }.frame(maxWidth:.infinity).frame(height:39)
                .background(Color(red:0.12,green:0.39,blue:0.85),in:RoundedRectangle(cornerRadius:9))
                .contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top,12).help("Open the IVEDITOR download page")
            Text("iveditor.ivvideo.com").font(.system(size:11)).foregroundStyle(.secondary)
                .frame(maxWidth:.infinity).padding(.top,9)
        }
        .font(.system(size:14)).lineSpacing(1).fixedSize(horizontal:false,vertical:true)
        .foregroundStyle(.white).padding(.horizontal,28).padding(.top,16).padding(.bottom,20)
        .frame(width:504)
        .background(LinearGradient(colors:[Color(red:0.094,green:0.135,blue:0.22),
            Color(red:0.065,green:0.075,blue:0.10)],startPoint:.top,endPoint:.center))
        .environment(\.colorScheme,.dark).ignoresSafeArea()
    }
}
