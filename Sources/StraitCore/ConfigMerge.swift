import Foundation

public enum ConfigMerge {
    /// Three-way merge of an editor draft: every field the draft left at `base` takes its value
    /// from `current`, every field the draft changed keeps the draft's. Arrays count as one field.
    public static func rebase(draft: StraitConfig, base: StraitConfig, current: StraitConfig) -> StraitConfig {
        guard draft != base else { return current }
        guard let d = object(draft), let b = object(base), let c = object(current),
              let data = try? JSONSerialization.data(withJSONObject: merge(d, b, c)),
              let merged = try? JSONDecoder().decode(StraitConfig.self, from: data)
        else { return draft }
        return merged
    }

    private static func object(_ config: StraitConfig) -> Any? {
        (try? JSONEncoder().encode(config)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    private static func merge(_ draft: Any, _ base: Any?, _ current: Any?) -> Any {
        if let d = draft as? [String: Any], let b = base as? [String: Any], let c = current as? [String: Any] {
            var out = c
            for (key, value) in d {
                out[key] = merge(value, b[key], c[key])
            }
            return out
        }
        guard let base, equal(draft, base) else { return draft }
        return current ?? draft
    }

    private static func equal(_ a: Any, _ b: Any) -> Bool {
        guard let x = try? JSONSerialization.data(withJSONObject: [a], options: .sortedKeys),
              let y = try? JSONSerialization.data(withJSONObject: [b], options: .sortedKeys)
        else { return false }
        return x == y
    }
}
