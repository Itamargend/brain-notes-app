// From repo root on macOS: swift App/Tools/make-icon.swift
import AppKit
import SwiftUI

let masterImage = NSImage(contentsOfFile: "App/Tools/BrainIconFrame110.png")!

@MainActor
func render(_ path: String, black: Bool = false, side: CGFloat = 696) throws {
    let ink: Color = black ? .black : .white
    let stroke = ink.mask {
        Image(nsImage: masterImage)
            .resizable()
            .interpolation(.high)
            .frame(width: side, height: side)
    }
    .frame(width: side, height: side)
    let mark = ZStack { stroke }
        .frame(width: 1024, height: 1024)
    let renderer = ImageRenderer(content: mark)
    renderer.scale = 1
    let rep = NSBitmapImageRep(cgImage: renderer.cgImage!)
    let target = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try rep.representation(using: .png, properties: [:])!.write(to: target)
}

try MainActor.assumeIsolated {
    try render("App/Brain.icon/Assets/Ink.png", black: true)
    try render("App/Brain.icon/Assets/Paper.png")
    try render("App/Assets.xcassets/BrainMark.imageset/orbit.png", black: true)
    try render("Brand/Brain-white.png", side: 960)
    try render("Brand/Brain-black.png", black: true, side: 960)
}
