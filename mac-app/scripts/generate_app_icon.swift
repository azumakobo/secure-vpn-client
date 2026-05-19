#!/usr/bin/env swift

import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("usage: generate_app_icon.swift <output-png>\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let size = NSSize(width: 1024, height: 1024)
let rect = NSRect(origin: .zero, size: size)

let image = NSImage(size: size)
image.lockFocus()

let backgroundRect = rect.insetBy(dx: 110, dy: 110)
let backgroundPath = NSBezierPath(roundedRect: backgroundRect, xRadius: 140, yRadius: 140)

NSColor(calibratedWhite: 0.03, alpha: 1.0).setFill()
rect.fill()

let glowGradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.77, green: 0.47, blue: 1.0, alpha: 0.95),
    NSColor(calibratedRed: 0.33, green: 0.10, blue: 0.78, alpha: 1.0),
    NSColor(calibratedRed: 0.08, green: 0.04, blue: 0.18, alpha: 1.0),
])!
glowGradient.draw(in: rect, relativeCenterPosition: NSPoint(x: 0.0, y: 0.15))

NSGraphicsContext.current?.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowBlurRadius = 42
shadow.shadowColor = NSColor(calibratedRed: 0.82, green: 0.62, blue: 1.0, alpha: 0.75)
shadow.shadowOffset = .zero
shadow.set()
let fillGradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.58, green: 0.23, blue: 0.98, alpha: 1.0),
    NSColor(calibratedRed: 0.24, green: 0.08, blue: 0.68, alpha: 1.0),
])!
fillGradient.draw(in: backgroundPath, angle: 90)
NSGraphicsContext.current?.restoreGraphicsState()

NSColor(calibratedRed: 0.22, green: 0.08, blue: 0.48, alpha: 0.9).setStroke()
backgroundPath.lineWidth = 2
backgroundPath.stroke()

func drawNetworkLine(from: NSPoint, to: NSPoint) {
    let path = NSBezierPath()
    path.move(to: from)
    path.line(to: to)
    path.lineWidth = 5
    NSColor(calibratedRed: 0.80, green: 0.55, blue: 1.0, alpha: 0.55).setStroke()
    path.stroke()
}

func drawNode(at point: NSPoint) {
    let nodeRect = NSRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24)
    let nodePath = NSBezierPath(ovalIn: nodeRect)
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 18
    shadow.shadowColor = NSColor(calibratedRed: 0.94, green: 0.87, blue: 1.0, alpha: 0.95)
    shadow.shadowOffset = .zero
    shadow.set()
    NSColor.white.setFill()
    nodePath.fill()
    NSGraphicsContext.current?.restoreGraphicsState()
}

let leftNode = NSPoint(x: 235, y: 512)
let leftUpper = NSPoint(x: 335, y: 616)
let leftLower = NSPoint(x: 214, y: 375)
let rightNode = NSPoint(x: 789, y: 512)
let rightUpper = NSPoint(x: 688, y: 616)
let rightLower = NSPoint(x: 810, y: 375)

drawNetworkLine(from: leftNode, to: leftUpper)
drawNetworkLine(from: leftNode, to: leftLower)
drawNetworkLine(from: NSPoint(x: 138, y: 458), to: leftNode)
drawNetworkLine(from: rightNode, to: rightUpper)
drawNetworkLine(from: rightNode, to: rightLower)
drawNetworkLine(from: rightNode, to: NSPoint(x: 887, y: 458))

[leftNode, leftUpper, leftLower, rightNode, rightUpper, rightLower].forEach(drawNode)

let arcColor = NSColor(calibratedRed: 0.92, green: 0.77, blue: 1.0, alpha: 0.88)
arcColor.setStroke()
for index in 0..<4 {
    let inset = CGFloat(index * 34)
    let arcRect = NSRect(x: 330 + inset * 0.3, y: 632 + inset * 0.25, width: 364 - inset * 0.6, height: 164 - inset * 0.45)
    let path = NSBezierPath()
    path.appendArc(withCenter: NSPoint(x: arcRect.midX, y: arcRect.minY), radius: arcRect.width / 2, startAngle: 0, endAngle: 180)
    path.lineWidth = 10
    path.stroke()
}

let tAttributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 292, weight: .black),
    .foregroundColor: NSColor.white,
]
let tString = NSAttributedString(string: "T", attributes: tAttributes)
tString.draw(at: NSPoint(x: 350, y: 435))

let tsukubaAttributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 54, weight: .bold),
    .foregroundColor: NSColor.white,
]
let vpnAttributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 152, weight: .black),
    .foregroundColor: NSColor.white,
]
NSAttributedString(string: "TSUKUBA", attributes: tsukubaAttributes).draw(at: NSPoint(x: 355, y: 332))
NSAttributedString(string: "VPN", attributes: vpnAttributes).draw(at: NSPoint(x: 350, y: 204))

image.unlockFocus()

guard
    let tiffData = image.tiffRepresentation,
    let bitmap = NSBitmapImageRep(data: tiffData),
    let pngData = bitmap.representation(using: .png, properties: [:])
else {
    fputs("failed to create png data\n", stderr)
    exit(1)
}

try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try pngData.write(to: outputURL)
