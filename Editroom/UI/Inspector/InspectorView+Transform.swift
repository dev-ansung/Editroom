import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The Transform section.
extension InspectorView {
    @ViewBuilder func transformSection(_ clips: [Clip]) -> some View {
        let ids = Set(clips.map(\.id))
        let tf = clips[0].transform ?? ClipTransform()
        let w = Double(model.project.width), h = Double(model.project.height)
        let live: (@escaping (inout ClipTransform) -> Void) -> Void = { body in
            model.live(autoCommit: false) { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) {
                    var t = p.clips[i].transform ?? ClipTransform()
                    body(&t)
                    p.clips[i].transform = t.isIdentity ? nil : t
                }
            }
        }
        let done: (Bool) -> Void = { if !$0 { model.commitLive() } }
        InspectorSection("Transform", menu: sectionMenu("Transform", source: clips.count == 1 ? clips[0] : nil, targets: clips,
                                                         apply: { $0.transform = $1.transform?.retimed(.scaled(from: $1.duration, to: $0.duration)) }, resettable: true,
                                                         reset: tf.isIdentity ? nil : {
            model.mutate { p in
                for i in p.clips.indices where ids.contains(p.clips[i].id) { p.clips[i].transform = nil }
            }
        }), collapsedByDefault: true, marked: !tf.isIdentity) {
            ParamRow(icon: .symbol("arrow.up.left.and.arrow.down.right"), label: "Scale", value: tf.scale * 100,
                     // Whole numbers, so it fits beside the zoom button (a typed 128.4 is kept, shown as 128%).
                     range: ParamSpec.scale.sliderRange, logarithmic: true, step: 1, format: { "\(Int($0.rounded()))%" },
                     onEditing: { began in
                         // Zooming: show the zoomed-in framing while its scale is set.
                         if began, clips.count == 1 { model.showZoomed(clips[0].id) }
                         done(began)
                     },
                     onChange: { v in live { t in
                         t.scale = ((v * 10).rounded() / 1000).clamped(to: ParamSpec.scale.range)
                         t.clampOffsets()
                     } },
                     inside: AnyView(RampButton(on: clips.allSatisfy { $0.transform?.zoom != nil },
                                                help: clips.allSatisfy({ $0.transform?.zoom != nil }) ? "Remove the zoom"
                                                    : "Zoom: move between the full frame and this scale over the clip") {
                         model.toggleZoom(clips.map(\.id))
                     }))
            // The first zooming clip's graph; with several picked, a change goes to each of them at the same points in
            // its own length.
            if let c = clips.first(where: { $0.transform?.zoom != nil }), let zoom = c.transform?.zoom {
                let zoomIDs = Set(clips.filter { $0.transform?.zoom != nil }.map(\.id))
                let apply: (ZoomMove, Double?, inout Project) -> Void = { z, scale, p in
                    for i in p.clips.indices where zoomIDs.contains(p.clips[i].id) {
                        var t = p.clips[i].transform ?? ClipTransform()
                        t.zoom = z.retimed(.scaled(from: c.duration, to: p.clips[i].duration))
                        if let scale { t.scale = scale; t.clampOffsets() }
                        p.clips[i].transform = t
                    }
                }
                ZoomGraph(clip: c, zoom: zoom, scale: c.transform?.scale ?? tf.scale, fps: model.project.fps, onEditing: { began in
                    model.showPlayheadTime = began
                    if !began {
                        model.commitLive()
                        if let back = zoomPlayhead { zoomPlayhead = nil; model.endPreview(returningTo: back) }
                        else if !model.isPlaying { model.endPreview(returningTo: model.playhead) }
                    }
                }, onChange: { z, scale, focus in
                    model.live(autoCommit: false) { p in apply(z, scale, &p) }
                    // The playhead and viewer follow the dot being dragged (never while playing), showing the
                    // new curve there without competing AVPlayer seeks or mid-drag settle flips.
                    if let focus, !model.isPlaying {
                        if zoomPlayhead == nil { zoomPlayhead = model.playhead }
                        model.previewAt(c.start + focus)
                    }
                }, onSet: { z in
                    model.mutate { p in apply(z, nil, &p) }
                })
                // Each clip starts its graph at its own height.
                .id(c.id)
                .transition(.opacity)
            }
            let xOn = clips.allSatisfy { $0.transform?.xMove != nil }
            let yOn = clips.allSatisfy { $0.transform?.yMove != nil }
            let sign: Double = tf.fills ? -1 : 1
            let reach = tf.axisReach
            let at = tf.zoomedOffset
            ParamRow(icon: .symbol("arrow.left.and.right"), label: "X", value: sign * at.x * w,
                     range: -reach * w...max(reach * w, 0.001), step: 1, format: { "\(Int($0.rounded()))" },
                     onEditing: { began in
                         if began, clips.count == 1 { model.showAxisTarget(clips[0].id, axis: .x) }
                         done(began)
                     },
                     onChange: { v in live { t in
                         let raw = sign * (v.rounded() / w)
                         t.x = t.clampedAxis(raw)
                     } },
                     inside: AnyView(RampButton(on: xOn,
                                                help: xOn ? "Remove the X animation"
                                                    : "Animate X: pan across the frame over the clip") {
                         model.toggleAxisMove(.x, clips.map(\.id))
                     }))
            if let c = clips.first(where: { $0.transform?.xMove != nil }), let xMove = c.transform?.xMove {
                let ctf = c.transform ?? tf
                let xIDs = Set(clips.filter { $0.transform?.xMove != nil }.map(\.id))
                let applyX: (AxisMove, Double?, inout Project) -> Void = { m, target, p in
                    for i in p.clips.indices where xIDs.contains(p.clips[i].id) {
                        var t = p.clips[i].transform ?? ClipTransform()
                        var scaled = m.retimed(.scaled(from: c.duration, to: p.clips[i].duration))
                        scaled.from = t.clampedAxis(scaled.from)
                        t.xMove = scaled
                        if let target { t.x = t.clampedAxis(target) }
                        p.clips[i].transform = t
                    }
                }
                AxisGraph(clip: c, move: xMove, target: ctf.zoomedOffset.x, reach: ctf.axisReach,
                          dimension: w, sign: ctf.fills ? -1 : 1, fps: model.project.fps,
                          onEditing: { began in
                              model.showPlayheadTime = began
                              if !began {
                                  model.commitLive()
                                  if let back = zoomPlayhead { zoomPlayhead = nil; model.endPreview(returningTo: back) }
                                  else if !model.isPlaying { model.endPreview(returningTo: model.playhead) }
                              }
                          },
                          onChange: { m, target, focus in
                              model.live(autoCommit: false) { p in applyX(m, target, &p) }
                              if let focus, !model.isPlaying {
                                  if zoomPlayhead == nil { zoomPlayhead = model.playhead }
                                  model.previewAt(c.start + focus)
                              }
                          },
                          onSet: { m in
                              model.mutate { p in applyX(m, nil, &p) }
                          })
                .id("\(c.id)-x")
                .transition(.opacity)
            }
            ParamRow(icon: .symbol("arrow.up.and.down"), label: "Y", value: sign * at.y * h,
                     range: -reach * h...max(reach * h, 0.001), step: 1, format: { "\(Int($0.rounded()))" },
                     onEditing: { began in
                         if began, clips.count == 1 { model.showAxisTarget(clips[0].id, axis: .y) }
                         done(began)
                     },
                     onChange: { v in live { t in
                         let raw = sign * (v.rounded() / h)
                         t.y = t.clampedAxis(raw)
                     } },
                     inside: AnyView(RampButton(on: yOn,
                                                help: yOn ? "Remove the Y animation"
                                                    : "Animate Y: tilt across the frame over the clip") {
                         model.toggleAxisMove(.y, clips.map(\.id))
                     }))
            if let c = clips.first(where: { $0.transform?.yMove != nil }), let yMove = c.transform?.yMove {
                let ctf = c.transform ?? tf
                let yIDs = Set(clips.filter { $0.transform?.yMove != nil }.map(\.id))
                let applyY: (AxisMove, Double?, inout Project) -> Void = { m, target, p in
                    for i in p.clips.indices where yIDs.contains(p.clips[i].id) {
                        var t = p.clips[i].transform ?? ClipTransform()
                        var scaled = m.retimed(.scaled(from: c.duration, to: p.clips[i].duration))
                        scaled.from = t.clampedAxis(scaled.from)
                        t.yMove = scaled
                        if let target { t.y = t.clampedAxis(target) }
                        p.clips[i].transform = t
                    }
                }
                AxisGraph(clip: c, move: yMove, target: ctf.zoomedOffset.y, reach: ctf.axisReach,
                          dimension: h, sign: ctf.fills ? -1 : 1, fps: model.project.fps,
                          onEditing: { began in
                              model.showPlayheadTime = began
                              if !began {
                                  model.commitLive()
                                  if let back = zoomPlayhead { zoomPlayhead = nil; model.endPreview(returningTo: back) }
                                  else if !model.isPlaying { model.endPreview(returningTo: model.playhead) }
                              }
                          },
                          onChange: { m, target, focus in
                              model.live(autoCommit: false) { p in applyY(m, target, &p) }
                              if let focus, !model.isPlaying {
                                  if zoomPlayhead == nil { zoomPlayhead = model.playhead }
                                  model.previewAt(c.start + focus)
                              }
                          },
                          onSet: { m in
                              model.mutate { p in applyY(m, nil, &p) }
                          })
                .id("\(c.id)-y")
                .transition(.opacity)
            }
            ParamRow(icon: .symbol("rotate.right"), label: "Rotation", value: tf.rotation ?? 0,
                     range: ParamSpec.rotation.sliderRange, step: 1, format: { "\(Int($0.rounded()))°" },
                     onEditing: done,
                     onChange: { v in live { t in
                         let deg = v.rounded().clamped(to: ParamSpec.rotation.range)
                         t.rotation = abs(deg) < 1e-9 ? nil : deg
                     } })
            if let keys = tf.keyframes, !keys.isEmpty {
                HStack {
                    Text("\(keys.count) keyframes set the framing")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove") {
                        model.mutate { p in
                            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                                p.clips[i].transform?.keyframes = nil
                                if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
                            }
                        }
                    }
                    .buttonStyle(.borderless).font(.system(size: 11.5))
                }
            }
        }
    }

    /// A number to a tenth ("12.5"), whole numbers without the ".0" ("12").
    static func tenths(_ v: Double) -> String {
        let t = (v * 10).rounded() / 10
        return t == t.rounded() ? "\(Int(t))" : String(format: "%.1f", t)
    }
}
