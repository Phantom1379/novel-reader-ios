import Foundation

final class LlamaService {
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private(set) var loadedPath: String?
    private var backendReady = false

    func load(path: String, context: Int32 = 4096) throws {
        unload()
        if !backendReady { llama_backend_init(); backendReady = true }
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 0
        guard let m = llama_model_load_from_file(path, mp) else { throw TransError.loadFailed }
        var cp = llama_context_default_params()
        cp.n_ctx = UInt32(context)
        cp.n_batch = 512
        let cores = Int32(ProcessInfo.processInfo.activeProcessorCount)
        cp.n_threads = max(2, cores - 2)
        cp.n_threads_batch = cp.n_threads
        var c = llama_init_from_model(m, cp)
        if c == nil, cp.n_ctx > 2048 {
            cp.n_ctx = 2048
            c = llama_init_from_model(m, cp)
        }
        guard let loaded = c else { llama_model_free(m); throw TransError.loadFailed }
        model = m
        ctx = loaded
        loadedPath = path
    }

    func unload() {
        if let c = ctx { llama_free(c); ctx = nil }
        if let m = model { llama_model_free(m); model = nil }
        loadedPath = nil
    }

    private func prompt(for messages: [(String, String)], template: String) -> String {
        var p = ""
        if template == "llama3" {
            for (r, c) in messages { p += "<|start_header_id|>\(r)<|end_header_id|>\n\n\(c)<|eot_id|>" }
            p += "<|start_header_id|>assistant<|end_header_id|>\n\n"
        } else {
            for (r, c) in messages { p += "<|im_start|>\(r)\n\(c)<|im_end|>\n" }
            p += "<|im_start|>assistant\n"
        }
        return p
    }

    private func tokenCount(_ vocab: OpaquePointer?, _ text: String) -> Int {
        let byteCount = Int32(text.utf8CString.count)
        let required = -llama_tokenize(vocab, text, byteCount, nil, 0, true, true)
        return required > 0 ? Int(required) : Int.max
    }

    func complete(messages: [(String, String)], template: String, temperature: Float,
                  maxTokens: Int = 512, isCancelled: @escaping () -> Bool = { false },
                  onDelta: @escaping (String) -> Void) throws -> String {
        guard let m = model, let c = ctx else { throw TransError.notLoaded }
        // Fresh memory for every reply: without this, the previous turn's context
        // leaks into the next answer and replies go wrong after the first message.
        if let mem = llama_get_memory(c) { llama_memory_clear(mem, true) }

        let vocab = llama_model_get_vocab(m)
        let budget = Int(llama_n_ctx(c))
        let cap = min(maxTokens, max(64, budget / 4))

        var msgs = messages
        // Trim old turns (never the system prompt) until prompt + reply fit the context.
        while msgs.count > 2,
              tokenCount(vocab, prompt(for: msgs, template: template)) + cap + 8 > budget,
              let drop = msgs.firstIndex(where: { $0.0 != "system" }) {
            msgs.remove(at: drop)
        }

        let text = prompt(for: msgs, template: template)
        let byteCount = Int32(text.utf8CString.count)
        let required = -llama_tokenize(vocab, text, byteCount, nil, 0, true, true)
        guard required > 0 else { throw TransError.tokenizeFailed }
        var tokens = [llama_token](repeating: 0, count: Int(required))
        let nTok = llama_tokenize(vocab, text, byteCount, &tokens, required, true, true)
        guard nTok > 0 else { throw TransError.tokenizeFailed }

        var i = 0
        while i < Int(nTok) {
            let end = min(i + 512, Int(nTok))
            var chunk = Array(tokens[i..<end])
            if llama_decode(c, llama_batch_get_one(&chunk, Int32(chunk.count))) != 0 {
                throw TransError.decodeFailed
            }
            i = end
        }

        let chainParams = llama_sampler_chain_default_params()
        let smpl = llama_sampler_chain_init(chainParams)
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature))
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(UInt32.random(in: 0...UInt32.max)))

        var out = ""
        let stops = ["<|im_end|>", "<|eot_id|>", "<|end_of_text|>"]
        for _ in 0..<maxTokens {
            if isCancelled() { break }
            let tok = llama_sampler_sample(smpl, c, -1)
            if llama_vocab_is_eog(vocab, tok) { break }
            var buf = [CChar](repeating: 0, count: 512)
            var n = llama_token_to_piece(vocab, tok, &buf, 512, 0, true)
            if n < 0 {
                let need = -Int(n)
                buf = [CChar](repeating: 0, count: need)
                n = llama_token_to_piece(vocab, tok, &buf, Int32(need), 0, true)
            }
            if n > 0 {
                let bytes = buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }
                out += String(decoding: bytes, as: UTF8.self)
                var stopped = false
                for s in stops {
                    if let r = out.range(of: s) {
                        out = String(out[..<r.lowerBound])
                        stopped = true
                        break
                    }
                }
                if stopped {
                    llama_sampler_free(smpl)
                    onDelta(out)
                    return out
                }
                onDelta(out)
            }
            var one = [tok]
            if llama_decode(c, llama_batch_get_one(&one, 1)) != 0 { break }
        }
        llama_sampler_free(smpl)
        return out
    }
}

enum TransError: Error {
    case loadFailed, notLoaded, tokenizeFailed, decodeFailed
}

extension LlamaService {
    // ChatML (Qwen) template, system + user, returns the reply text.
    func translate(system: String, user: String, maxTokens: Int = 1200, temperature: Float = 0.25) throws -> String {
        try complete(messages: [("system", system), ("user", user)],
                     template: "chatml", temperature: temperature,
                     maxTokens: maxTokens, isCancelled: { false }, onDelta: { _ in })
    }
}
