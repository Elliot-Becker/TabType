import Foundation
public typealias vDSP_Length = UInt
public func vDSP_maxv(_ x: UnsafePointer<Float>, _ stride: Int, _ y: inout Float, _ n: UInt) {
  y = UnsafeBufferPointer(start:x,count:Int(n)).max()!
}
public func vDSP_vsadd(_ x: UnsafePointer<Float>,_ stride: Int, _ v: inout Float, _ y: UnsafeMutablePointer<Float>, _ strideY:Int, _ n:UInt) {
  for i in 0..<Int(n) { y[i] = x[i] + v }
}
public func vvexpf(_ y: UnsafeMutablePointer<Float>,_ x: UnsafePointer<Float>, _ n: inout Int32) {
  for i in 0..<Int(n) { y[i] = exp(x[i]) }
}
public func vDSP_sve(_ x: UnsafePointer<Float>, _ stride: Int, _ y: inout Float, _ n: UInt) {
  y = UnsafeBufferPointer(start:x,count:Int(n)).reduce(Float(0),+)
}
public func vDSP_maxvi(_ x: UnsafePointer<Float>, _ stride:Int, _ y: inout Float, _ index: inout UInt, _ n: UInt) {
  let p = UnsafeBufferPointer(start:x,count:Int(n))
  let offset = p.indices.max(by: {x[$0] < x[$1]})!
  y = p[offset]; index = UInt(offset)
}
public func vDSP_dotpr(_ x: UnsafePointer<Float>, _ strideX:Int, _ y:UnsafePointer<Float>, _ strideY:Int, _ z:inout Float, _ n:UInt) {
  z = 0
  for i in 0..<Int(n) { z += x[i] * y[i] }
}
