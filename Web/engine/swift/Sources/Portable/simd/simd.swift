// The simd functions Paintbrush uses, over the standard library's SIMD types.

@inlinable public func simd_clamp<T: BinaryFloatingPoint>(_ x: T, _ low: T, _ high: T) -> T { min(max(x, low), high) }
@inlinable public func simd_clamp<V: SIMD>(_ x: V, _ low: V, _ high: V) -> V where V.Scalar: FloatingPoint { x.clamped(lowerBound: low, upperBound: high) }
