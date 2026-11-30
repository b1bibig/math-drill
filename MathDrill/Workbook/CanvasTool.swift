import SwiftUI
import PencilKit

enum PenColor: String, CaseIterable, Equatable {
    case black
    case blue
    case red

    var uiColor: UIColor {
        switch self {
        case .black: return UIColor(white: 0.05, alpha: 1)
        case .blue: return UIColor(red: 0.05, green: 0.25, blue: 0.85, alpha: 1)
        case .red: return UIColor(red: 0.85, green: 0.1, blue: 0.1, alpha: 1)
        }
    }

    var color: Color { Color(uiColor: uiColor) }
}

enum CanvasTool: Equatable {
    case pen(PenColor)
    case highlighter
    case eraser

    var pkTool: PKTool {
        switch self {
        case .pen(let color):
            return PKInkingTool(.pen, color: color.uiColor, width: 2.5)
        case .highlighter:
            return PKInkingTool(.marker, color: UIColor.systemYellow, width: 18)
        case .eraser:
            return PKEraserTool(.bitmap)
        }
    }
}
