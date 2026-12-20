import SceneKit
import SwiftUI
import UIKit

/// Cena 3D com um sedã genérico montado com formas simples, girando devagar.
/// Não reproduz o desenho de nenhum modelo. O capô acende quando há alerta.
final class CarScene: ObservableObject {

    let scene = SCNScene()
    let cameraNode = SCNNode()
    private let hoodMaterial = SCNMaterial()

    init() {
        build()
    }

    /// Destaca o compartimento do motor com a cor do alerta, ou apaga o destaque.
    func setAlert(_ color: UIColor?) {
        hoodMaterial.emission.contents = color ?? UIColor.black
    }

    private func material(_ color: UIColor, shininess: CGFloat = 0.5) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = color
        material.specular.contents = UIColor(white: 1, alpha: 0.9)
        material.shininess = shininess
        return material
    }

    private func box(_ width: CGFloat, _ height: CGFloat, _ length: CGFloat, chamfer: CGFloat,
                     _ material: SCNMaterial, at position: SCNVector3) -> SCNNode {
        let geometry = SCNBox(width: width, height: height, length: length, chamferRadius: chamfer)
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.position = position
        return node
    }

    private func build() {
        scene.background.contents = Self.backgroundImage()

        let paint = material(UIColor(red: 0.74, green: 0.77, blue: 0.82, alpha: 1), shininess: 0.8)
        let glass = material(UIColor(red: 0.05, green: 0.08, blue: 0.13, alpha: 1), shininess: 1.0)
        let rubber = material(UIColor(white: 0.05, alpha: 1), shininess: 0.1)
        let rim = material(UIColor(white: 0.70, alpha: 1), shininess: 0.9)
        let dark = material(UIColor(white: 0.10, alpha: 1), shininess: 0.2)

        let car = SCNNode()

        // Carroceria, cabine e teto
        car.addChildNode(box(4.3, 0.62, 1.72, chamfer: 0.22, paint, at: SCNVector3(0, 0.72, 0)))
        car.addChildNode(box(2.25, 0.60, 1.50, chamfer: 0.24, glass, at: SCNVector3(-0.25, 1.27, 0)))
        car.addChildNode(box(1.70, 0.08, 1.40, chamfer: 0.04, paint, at: SCNVector3(-0.25, 1.59, 0)))
        // Colunas centrais
        car.addChildNode(box(0.10, 0.56, 1.52, chamfer: 0.02, paint, at: SCNVector3(-0.22, 1.27, 0)))
        // Para-choques e saias
        car.addChildNode(box(4.36, 0.20, 1.76, chamfer: 0.08, dark, at: SCNVector3(0, 0.42, 0)))

        // Capô (acende em caso de alerta)
        hoodMaterial.lightingModel = .blinn
        hoodMaterial.diffuse.contents = UIColor(red: 0.74, green: 0.77, blue: 0.82, alpha: 1)
        hoodMaterial.specular.contents = UIColor.white
        hoodMaterial.emission.contents = UIColor.black
        car.addChildNode(box(1.20, 0.03, 1.50, chamfer: 0.01, hoodMaterial, at: SCNVector3(1.45, 1.04, 0)))

        // Faróis e lanternas
        let headlight = SCNMaterial()
        headlight.diffuse.contents = UIColor.white
        headlight.emission.contents = UIColor(red: 1.0, green: 0.95, blue: 0.75, alpha: 1)
        let taillight = SCNMaterial()
        taillight.diffuse.contents = UIColor.red
        taillight.emission.contents = UIColor(red: 0.75, green: 0.05, blue: 0.05, alpha: 1)
        for side in [Float(-0.58), Float(0.58)] {
            car.addChildNode(box(0.06, 0.16, 0.40, chamfer: 0.02, headlight, at: SCNVector3(2.14, 0.82, side)))
            car.addChildNode(box(0.06, 0.16, 0.36, chamfer: 0.02, taillight, at: SCNVector3(-2.14, 0.84, side)))
        }

        // Rodas
        for x in [Float(-1.38), Float(1.38)] {
            for z in [Float(-0.86), Float(0.86)] {
                let tire = SCNCylinder(radius: 0.36, height: 0.24)
                tire.materials = [rubber]
                let wheel = SCNNode(geometry: tire)
                wheel.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
                wheel.position = SCNVector3(x, 0.36, z)
                let hub = SCNCylinder(radius: 0.21, height: 0.26)
                hub.materials = [rim]
                wheel.addChildNode(SCNNode(geometry: hub))
                car.addChildNode(wheel)
            }
        }
        scene.rootNode.addChildNode(car)
        car.runAction(.repeatForever(.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: 30)))

        // Plataforma
        let platformGeometry = SCNCylinder(radius: 3.3, height: 0.04)
        platformGeometry.materials = [material(UIColor(red: 0.10, green: 0.14, blue: 0.24, alpha: 1), shininess: 0.6)]
        let platform = SCNNode(geometry: platformGeometry)
        platform.position = SCNVector3(0, -0.02, 0)
        scene.rootNode.addChildNode(platform)

        // Luzes
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 450
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .omni
        key.light?.intensity = 1100
        key.position = SCNVector3(4, 7, 6)
        scene.rootNode.addChildNode(key)

        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .omni
        fill.light?.intensity = 500
        fill.position = SCNVector3(-6, 4, -4)
        scene.rootNode.addChildNode(fill)

        // Câmera
        let camera = SCNCamera()
        camera.fieldOfView = 34
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 2.7, 8.6)
        cameraNode.look(at: SCNVector3(0, 0.75, 0))
        scene.rootNode.addChildNode(cameraNode)
    }

    private static func backgroundImage() -> UIImage {
        let size = CGSize(width: 16, height: 256)
        return UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor(red: 0.13, green: 0.22, blue: 0.42, alpha: 1).cgColor,
                          UIColor(red: 0.03, green: 0.05, blue: 0.11, alpha: 1).cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }
}

struct Car3DView: View {
    @ObservedObject var holder: CarScene

    var body: some View {
        SceneView(scene: holder.scene, pointOfView: holder.cameraNode, options: [], antialiasingMode: .multisampling4X)
            .accessibilityHidden(true)
    }
}
