defmodule Caracola.Digest.SHA512256 do
  @moduledoc false

  # SHA-512/256 (FIPS 180-4). OTP 28 and later hash this in `:crypto`. OTP 27
  # raises `:badarg` for `:sha512_256`, so `Caracola.Digest` uses this
  # implementation there. It is not truncated SHA-512: the initial values
  # differ, and the digest is the first 256 bits.

  import Bitwise

  @mask 0xFFFFFFFFFFFFFFFF

  # First 64 bits of the fractional parts of the square roots of the first
  # eight primes, after the SHA-512/t IV generation with t = 256.
  @iv {
    0x22312194FC2BF72C,
    0x9F555FA3C84C64C2,
    0x2393B86B6F53B151,
    0x963877195940EABD,
    0x96283EE2A88EFFE3,
    0xBE5E1E2553863992,
    0x2B0199FC2C85B8AA,
    0x0EB72DDC81C52CA2
  }

  # Same eighty constants as SHA-512.
  @k {
    0x428A2F98D728AE22,
    0x7137449123EF65CD,
    0xB5C0FBCFEC4D3B2F,
    0xE9B5DBA58189DBBC,
    0x3956C25BF348B538,
    0x59F111F1B605D019,
    0x923F82A4AF194F9B,
    0xAB1C5ED5DA6D8118,
    0xD807AA98A3030242,
    0x12835B0145706FBE,
    0x243185BE4EE4B28C,
    0x550C7DC3D5FFB4E2,
    0x72BE5D74F27B896F,
    0x80DEB1FE3B1696B1,
    0x9BDC06A725C71235,
    0xC19BF174CF692694,
    0xE49B69C19EF14AD2,
    0xEFBE4786384F25E3,
    0x0FC19DC68B8CD5B5,
    0x240CA1CC77AC9C65,
    0x2DE92C6F592B0275,
    0x4A7484AA6EA6E483,
    0x5CB0A9DCBD41FBD4,
    0x76F988DA831153B5,
    0x983E5152EE66DFAB,
    0xA831C66D2DB43210,
    0xB00327C898FB213F,
    0xBF597FC7BEEF0EE4,
    0xC6E00BF33DA88FC2,
    0xD5A79147930AA725,
    0x06CA6351E003826F,
    0x142929670A0E6E70,
    0x27B70A8546D22FFC,
    0x2E1B21385C26C926,
    0x4D2C6DFC5AC42AED,
    0x53380D139D95B3DF,
    0x650A73548BAF63DE,
    0x766A0ABB3C77B2A8,
    0x81C2C92E47EDAEE6,
    0x92722C851482353B,
    0xA2BFE8A14CF10364,
    0xA81A664BBC423001,
    0xC24B8B70D0F89791,
    0xC76C51A30654BE30,
    0xD192E819D6EF5218,
    0xD69906245565A910,
    0xF40E35855771202A,
    0x106AA07032BBD1B8,
    0x19A4C116B8D2D0C8,
    0x1E376C085141AB53,
    0x2748774CDF8EEB99,
    0x34B0BCB5E19B48A8,
    0x391C0CB3C5C95A63,
    0x4ED8AA4AE3418ACB,
    0x5B9CCA4F7763E373,
    0x682E6FF3D6B2B8A3,
    0x748F82EE5DEFB2FC,
    0x78A5636F43172F60,
    0x84C87814A1F0AB72,
    0x8CC702081A6439EC,
    0x90BEFFFA23631E28,
    0xA4506CEBDE82BDE9,
    0xBEF9A3F7B2C67915,
    0xC67178F2E372532B,
    0xCA273ECEEA26619C,
    0xD186B8C721C0C207,
    0xEADA7DD6CDE0EB1E,
    0xF57D4F7FEE6ED178,
    0x06F067AA72176FBA,
    0x0A637DC5A2C898A6,
    0x113F9804BEF90DAE,
    0x1B710B35131C471B,
    0x28DB77F523047D84,
    0x32CAAB7B40C72493,
    0x3C9EBE0A15C9BEBC,
    0x431D67C49C100D4C,
    0x4CC5D4BECB3E42B6,
    0x597F299CFC657E2A,
    0x5FCB6FAB3AD6FAEC,
    0x6C44198C4A475817
  }

  @spec hash(iodata()) :: <<_::256>>
  def hash(data) do
    data
    |> IO.iodata_to_binary()
    |> pad()
    |> blocks(@iv)
    |> first_256()
  end

  defp pad(data) do
    bits = bit_size(data)
    # 0x80, then zeros, until the length is 112 bytes mod 128. The 128-bit
    # bit-length follows (FIPS 180-4 §5.1.2).
    zeros = rem(111 - rem(byte_size(data), 128) + 128, 128)
    <<data::binary, 0x80, 0::size(zeros * 8), bits::unsigned-big-128>>
  end

  defp blocks(<<>>, state), do: state

  defp blocks(<<block::binary-size(128), rest::binary>>, state) do
    blocks(rest, compress(state, schedule(block)))
  end

  defp schedule(block) do
    words =
      for <<word::unsigned-big-64 <- block>>, reduce: {0, %{}} do
        {i, words} -> {i + 1, Map.put(words, i, word)}
      end
      |> elem(1)

    Enum.reduce(16..79, words, fn t, words ->
      Map.put(words, t, next_word(words, t))
    end)
  end

  defp next_word(words, t) do
    add([
      sigma1(Map.fetch!(words, t - 2)),
      Map.fetch!(words, t - 7),
      sigma0(Map.fetch!(words, t - 15)),
      Map.fetch!(words, t - 16)
    ])
  end

  defp compress(state, w) do
    {a, b, c, d, e, f, g, h} =
      Enum.reduce(0..79, state, fn t, {a, b, c, d, e, f, g, h} ->
        t1 = add([h, sum1(e), ch(e, f, g), elem(@k, t), Map.fetch!(w, t)])
        t2 = add([sum0(a), maj(a, b, c)])
        {add([t1, t2]), a, b, c, add([d, t1]), e, f, g}
      end)

    {h0, h1, h2, h3, h4, h5, h6, h7} = state

    {
      add([h0, a]),
      add([h1, b]),
      add([h2, c]),
      add([h3, d]),
      add([h4, e]),
      add([h5, f]),
      add([h6, g]),
      add([h7, h])
    }
  end

  defp first_256({a, b, c, d, _, _, _, _}) do
    <<a::unsigned-big-64, b::unsigned-big-64, c::unsigned-big-64, d::unsigned-big-64>>
  end

  defp ch(x, y, z), do: bxor(band(x, y), band(bnot64(x), z))
  defp maj(x, y, z), do: bxor(bxor(band(x, y), band(x, z)), band(y, z))

  defp sum0(x), do: bxor(rotr(x, 28), bxor(rotr(x, 34), rotr(x, 39)))
  defp sum1(x), do: bxor(rotr(x, 14), bxor(rotr(x, 18), rotr(x, 41)))
  defp sigma0(x), do: bxor(rotr(x, 1), bxor(rotr(x, 8), shr(x, 7)))
  defp sigma1(x), do: bxor(rotr(x, 19), bxor(rotr(x, 61), shr(x, 6)))

  defp rotr(x, n), do: band(bor(shr(x, n), bsl(band(x, @mask), 64 - n)), @mask)
  defp shr(x, n), do: bsr(band(x, @mask), n)
  defp bnot64(x), do: band(bnot(x), @mask)

  defp add(words), do: band(Enum.sum(words), @mask)
end
