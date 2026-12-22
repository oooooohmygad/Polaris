import ModelIO
import SceneKit
import SceneKit.ModelIO
import UIKit

/// 把官方车模收成地图用的立体场景：贴地、略俯视、可按航向绕 Y 转。
enum ReplayMapModel {
    private static var fileCache: [String: SCNScene] = [:]
    private static var vinCache: [String: SCNScene] = [:]

    static func cached(vin: String) -> SCNScene? {
        vinCache[vin]
    }

    static func prepared(from source: SCNScene, vin: String? = nil) -> SCNScene {
        if let vin, let hit = vinCache[vin] { return hit }
        let scene = makeMapScene(from: source)
        if let vin { vinCache[vin] = scene }
        return scene
    }

    static func scene(from file: URL, vin: String? = nil) -> SCNScene? {
        if let vin, let hit = vinCache[vin] { return hit }
        if let cached = fileCache[file.path] {
            if let vin { vinCache[vin] = cached }
            return cached
        }
        guard let loaded = load(file), hasMesh(loaded) else { return nil }
        let ready = makeMapScene(from: loaded)
        fileCache[file.path] = ready
        if let vin { vinCache[vin] = ready }
        return ready
    }

    private static func load(_ file: URL) -> SCNScene? {
        let options: [SCNSceneSource.LoadingOption: Any] = [
            .createNormalsIfAbsent: true,
            .convertToYUp: true,
            .checkConsistency: false
        ]
        if let scene = try? SCNScene(url: file, options: options), hasMesh(scene) {
            return scene
        }
        let asset = MDLAsset(url: file)
        asset.loadTextures()
        guard asset.count > 0 else { return nil }
        let scene = SCNScene(mdlAsset: asset)
        return hasMesh(scene) ? scene : nil
    }

    private static func hasMesh(_ scene: SCNScene) -> Bool {
        var found = false
        scene.rootNode.enumerateChildNodes { node, stop in
            if node.geometry != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private static func makeMapScene(from source: SCNScene) -> SCNScene {
        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        scene.lightingEnvironment.contents = VehicleSceneBuilder.skyTexture()
        scene.lightingEnvironment.intensity = 1.35

        let yaw = SCNNode()
        yaw.name = "replay-yaw"

        for child in source.rootNode.childNodes {
            if child.camera != nil { continue }
            if child.light != nil { continue }
            if child.name == "orbit" { continue }
            if child.geometry is SCNPlane { continue }
            let clone = child.clone()
            stripCameras(clone)
            yaw.addChildNode(clone)
        }

        fit(yaw)
        scene.rootNode.addChildNode(yaw)

        let shadow = VehicleSceneBuilder.groundNode()
        shadow.scale = SCNVector3(0.82, 1, 0.58)
        shadow.eulerAngles.y = 0.18
        scene.rootNode.addChildNode(shadow)

        let lights = VehicleSceneBuilder.lightRig()
        lights.name = "replay-lights"
        scene.rootNode.addChildNode(lights)

        let camera = SCNNode()
        camera.name = "replay-cam"
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 30
        camera.camera?.zNear = 0.04
        camera.camera?.zFar = 40
        camera.camera?.wantsHDR = true
        camera.camera?.wantsExposureAdaptation = false
        camera.camera?.bloomIntensity = 0.18
        camera.camera?.bloomThreshold = 0.85
        // 后上方 3/4：和地图追车俯仰对齐，车头朝画面上沿
        camera.position = SCNVector3(0.42, 1.12, 2.48)
        camera.look(at: SCNVector3(0, 0.26, 0.12))
        scene.rootNode.addChildNode(camera)
        return scene
    }

    private static func stripCameras(_ node: SCNNode) {
        if node.camera != nil || node.light != nil {
            node.removeFromParentNode()
            return
        }
        for child in node.childNodes {
            stripCameras(child)
        }
    }

    private static func fit(_ node: SCNNode) {
        var minX = Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var minZ = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        var maxZ = -Float.greatestFiniteMagnitude

        node.enumerateHierarchy { child, _ in
            guard child.geometry != nil else { return }
            let (low, high) = child.boundingBox
            for x in [low.x, high.x] {
                for y in [low.y, high.y] {
                    for z in [low.z, high.z] {
                        let point = child.convertPosition(SCNVector3(x, y, z), to: node)
                        minX = min(minX, point.x)
                        minY = min(minY, point.y)
                        minZ = min(minZ, point.z)
                        maxX = max(maxX, point.x)
                        maxY = max(maxY, point.y)
                        maxZ = max(maxZ, point.z)
                    }
                }
            }
        }

        guard maxX > minX, maxY > minY else { return }
        let longest = max(maxX - minX, max(maxY - minY, max(maxZ - minZ, 0.001)))
        guard longest > 0 else { return }
        let scale = 2.05 / longest
        node.scale = SCNVector3(scale, scale, scale)
        node.position = SCNVector3(
            -(minX + maxX) / 2 * scale,
            -minY * scale,
            -(minZ + maxZ) / 2 * scale
        )
    }
}
