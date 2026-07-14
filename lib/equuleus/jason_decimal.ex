# `jason` only defines `Jason.Encoder` for `Decimal`
# (deps/jason/lib/encoder.ex) if `Decimal` was already compiled by the time
# `jason` itself compiled — but `jason` declares no dependency on `decimal`,
# so that ordering isn't guaranteed and can silently lose the race on a given
# machine/CI run, baking in the missing impl until `jason` is force-recompiled.
# Provide our own, guarded against the case where jason's own impl did land.
unless Code.ensure_loaded?(Jason.Encoder.Decimal) do
  defimpl Jason.Encoder, for: Decimal do
    def encode(value, opts) do
      Jason.Encode.string(Decimal.to_string(value), opts)
    end
  end
end
