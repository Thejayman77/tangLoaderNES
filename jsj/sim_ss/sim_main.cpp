// Save-state simulation driver (Verilator). JSJ Designs LLC, 2026. GPLv3.
//
//   obj/Vtb_ss ROM FRAMES [options]
//     --pads "F:MASK,F:MASK,..."  pad 1 from frame F on (NES order: 0x80 right
//                                 0x40 left 0x20 down 0x10 up 0x08 start 0x04
//                                 select 0x02 B 0x01 A)
//     --ppm DIR                   write frame_NNNN.ppm every --every frames
//     --every N
//     --measure                   print the state chain length and exit
//     --ss A M SEED               save-state test: save at a random clock in
//                                 frame A, play M frames (hashes H1), play on,
//                                 load the state, play the same M frames again
//                                 (H2); exit 0 when H1 == H2, frame by frame.
//                                 Also checks a run with no save at all (H0).
// Prints one line per frame: frame number, picture hash, sound hash.
#include "Vtb_ss.h"
#include "verilated.h"
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <map>

static Vtb_ss *top;
static uint64_t clocks;

static void tick() {
    top->clk = 0; top->eval();
    top->clk = 1; top->eval();
    clocks++;
}

static std::map<int, int> pads;   // frame -> pad mask from then on
static int pad_at(int f) {
    int m = 0;
    for (auto &p : pads) if (p.first <= f) m = p.second;
    return m;
}

static uint64_t fnv(uint64_t h, uint64_t v) { return (h ^ v) * 1099511628211ull; }

static uint8_t fb[240][256];
static const uint8_t pal[64][3] = {
    {84,84,84},{0,30,116},{8,16,144},{48,0,136},{68,0,100},{92,0,48},{84,4,0},{60,24,0},{32,42,0},{8,58,0},{0,64,0},{0,60,0},{0,50,60},{0,0,0},{0,0,0},{0,0,0},
    {152,150,152},{8,76,196},{48,50,236},{92,30,228},{136,20,176},{160,20,100},{152,34,32},{120,60,0},{84,90,0},{40,114,0},{8,124,0},{0,118,40},{0,102,120},{0,0,0},{0,0,0},{0,0,0},
    {236,238,236},{76,154,236},{120,124,236},{176,98,236},{228,84,236},{236,88,180},{236,106,100},{212,136,32},{160,170,0},{116,196,0},{76,208,32},{56,204,108},{56,180,204},{60,60,60},{0,0,0},{0,0,0},
    {236,238,236},{168,204,236},{188,188,236},{212,178,236},{236,174,236},{236,174,212},{236,180,176},{228,196,144},{204,210,120},{180,222,120},{168,226,144},{152,226,180},{160,214,228},{160,162,160},{0,0,0},{0,0,0}};

static void write_ppm(const char *path) {
    FILE *f = fopen(path, "wb");
    if (!f) return;
    fprintf(f, "P6\n256 240\n255\n");
    for (int y = 0; y < 240; y++)
        for (int x = 0; x < 256; x++) fwrite(pal[fb[y][x] & 63], 1, 3, f);
    fclose(f);
}

struct FrameOut { uint64_t pic, snd; };

// run until `n` more frames have ended (scanline enters 241)
static int frame_no;
static uint64_t snd_h = 1469598103934665603ull;
static uint16_t last_sample;
static bool quiet;
static void run_frames(int n, std::vector<FrameOut> *out, const char *ppm_dir, int every) {
    int prev_sl = top->scanline;
    while (n > 0) {
        top->pad1 = pad_at(frame_no);
        tick();
        int sl = top->scanline, cy = top->cycle;
        if (sl < 240 && cy < 256) fb[sl][cy] = top->color;
        if (top->sample != last_sample) { last_sample = top->sample; snd_h = fnv(snd_h, last_sample); }
        if (sl == 241 && prev_sl != 241) {
            uint64_t h = 1469598103934665603ull;
            for (int y = 0; y < 240; y++) for (int x = 0; x < 256; x++) h = fnv(h, fb[y][x]);
            if (out) out->push_back({h, snd_h});
            if (!quiet) printf("frame %5d pic %016llx snd %016llx\n", frame_no, (unsigned long long)h, (unsigned long long)snd_h);
            if (ppm_dir && every > 0 && frame_no % every == 0) {
                char p[512]; snprintf(p, sizeof p, "%s/frame_%04d.ppm", ppm_dir, frame_no);
                write_ppm(p);
            }
            snd_h = 1469598103934665603ull;
            frame_no++;
            n--;
        }
        prev_sl = sl;
    }
}

// ---- shell register port and byte stream (one clock in the sim) ----
static int creg(int addr, bool we, int wdata) {
    top->creg_addr = addr; top->creg_we = we; top->creg_wdata = wdata; top->creg_req = 1;
    tick();
    top->creg_req = 0;
    for (int i = 0; i < 70000; i++) {
        if (top->creg_ack) { int r = top->creg_rdata; tick(); return r; }
        tick();
    }
    fprintf(stderr, "creg 0x%04x: no answer\n", addr);
    exit(3);
}
static int creg_rd(int a) { return creg(a, false, 0); }
static void creg_wr(int a, int v) { creg(a, true, v); }
static void stream_byte(uint32_t addr, uint8_t d, int gap) {
    top->stream_addr = addr; top->stream_data = d; top->stream_stb = 1; tick();
    top->stream_stb = 0; for (int i = 0; i < gap - 1; i++) tick();
}

struct State {
    std::vector<uint8_t> chain;      // chain bits, packed as read (bit 0 first)
    int bits;
    std::vector<uint8_t> ppu;        // 320 bytes
    std::vector<uint8_t> ex;         // 1024 bytes: MMC5 expansion RAM
    std::map<uint32_t, std::vector<uint8_t>> sd;   // SDRAM blocks
    // harness context
    uint8_t fb[240][256];
    int frame_no;
    uint64_t snd_h;
    uint16_t last_sample;
    int prev_sl;
};

static const uint32_t blocks[][2] = {
    {0x380000, 0x800},   // CPU RAM
    {0x300000, 0x800},   // VRAM (CIRAM)
    {0x3C0000, 0x2000},  // cartridge RAM
    {0x200000, 0x2000},  // CHR RAM (CHR ROM games: harmless)
    {0x3FE000, 0x2000},  // extra CHR RAM / four-screen VRAM (some MMC3 boards)
    {0x3C2000, 0xE000},  // MMC5 cartridge RAM banks 1-7 (the S3 saves it for mapper 5 only)
    {0x202000, 0x2000},  // CPROM (13) CHR RAM 8-16 KB (the S3 saves it for mapper 13 only)
};

static void session_open() {
    creg_wr(0xD00, 1);
    for (int i = 0; i < 1000; i++) { if (creg_rd(0xD00) & 1) return; }
    fprintf(stderr, "session did not engage (status %02x)\n", creg_rd(0xD00));
    exit(3);
}
static void session_close() {
    creg_wr(0xD00, 0);
    for (int i = 0; i < 100; i++) tick();
    if (top->ss_busy) { fprintf(stderr, "session did not close\n"); exit(3); }
}
static int status() { return creg_rd(0xD00); }

static void ss_save(State &st) {
    session_open();
    int bits = creg_rd(0xD01) | creg_rd(0xD02) << 8;
    st.bits = bits;
    st.chain.clear();
    creg_wr(0xD08, 1);
    for (int k = 0; k < (bits + 7) / 8; k++) st.chain.push_back(creg_rd(0x1000 + k));
    int stv = status();
    if (!(stv & 4)) {
        fprintf(stderr, "save: signature not back in place (status %02x)\n", stv);
        // debug: find 0xC35A in the bit stream (bits leave sig[15] first)
        std::vector<int> bv;
        for (int i = 0; i < bits; i++) bv.push_back(st.chain[i / 8] >> (i % 8) & 1);
        for (int i = 0; i + 16 <= bits; i++) {
            int v = 0; for (int k = 0; k < 16; k++) v = v << 1 | bv[i + k];
            if (v == 0xC35A) fprintf(stderr, "  C35A at stream bit %d\n", i);
        }
        fprintf(stderr, "  first bytes %02x %02x %02x %02x, last %02x %02x %02x %02x\n", st.chain[0], st.chain[1], st.chain[2], st.chain[3],
            st.chain[st.chain.size()-4], st.chain[st.chain.size()-3], st.chain[st.chain.size()-2], st.chain[st.chain.size()-1]);
        exit(4);
    }
    st.ppu.resize(320);
    for (int i = 0; i < 320; i++) st.ppu[i] = creg_rd(0x1400 + i);
    st.ex.resize(1024);
    for (int i = 0; i < 1024; i++) st.ex[i] = creg_rd(0x1800 + i);
    for (auto &b : blocks) {
        std::vector<uint8_t> v(b[1]);
        creg_wr(0xD04, b[0] & 0xFF); creg_wr(0xD05, (b[0] >> 8) & 0xFF); creg_wr(0xD06, b[0] >> 16);
        for (uint32_t i = 0; i < b[1]; i += 0x2000) {
            creg_wr(0xD04, (b[0] + i) & 0xFF); creg_wr(0xD05, ((b[0] + i) >> 8) & 0xFF); creg_wr(0xD06, (b[0] + i) >> 16);
            uint32_t n = b[1] - i < 0x2000 ? b[1] - i : 0x2000;
            for (uint32_t k = 0; k < n; k++) v[i + k] = creg_rd(0x2000 + k);
        }
        st.sd[b[0]] = v;
    }
    session_close();
    memcpy(st.fb, fb, sizeof fb);
    st.frame_no = frame_no; st.snd_h = snd_h; st.last_sample = last_sample; st.prev_sl = top->scanline;
}

static void ss_load(const State &st, int gap) {
    session_open();
    int bits = creg_rd(0xD01) | creg_rd(0xD02) << 8;
    if (bits != st.bits) { fprintf(stderr, "load: chain length %d, state has %d\n", bits, st.bits); exit(4); }
    for (int k = 0; k < (bits + 7) / 8; k++) creg_wr(0x1000 + k, st.chain[k]);
    creg_wr(0xD08, 2);
    for (int i = 0; i < 320; i++) creg_wr(0x1400 + i, st.ppu[i]);
    for (int i = 0; i < 1024; i++) creg_wr(0x1800 + i, st.ex[i]);
    for (auto &kv : st.sd)
        for (uint32_t i = 0; i < kv.second.size(); i++)
            stream_byte(0x600000 | ((kv.first + i) & 0x1FFFFF), kv.second[i], gap);
    for (int i = 0; i < 20; i++) tick();
    int stv = status();
    if (!(stv & 4)) { fprintf(stderr, "load: signature wrong after load (status %02x)\n", stv); exit(4); }
    if (stv & 16) { fprintf(stderr, "load: stream overrun (status %02x)\n", stv); exit(4); }
    session_close();
    memcpy(fb, st.fb, sizeof fb);
    frame_no = st.frame_no; snd_h = st.snd_h; last_sample = st.last_sample;
}

static void pause_now() {
    top->pause = 1;
    for (int i = 0; i < 200; i++) tick();
}
static void resume_now() { top->pause = 0; }

static int measure() {
    // shift a single 1 through a chain of zeros and count
    top->ss_test = 1; top->pause = 1;
    for (int i = 0; i < 200; i++) tick();
    top->ss_test_en = 1; top->ss_test_i = 0;
    for (int i = 0; i < 70000; i++) tick();
    top->ss_test_i = 1; tick(); top->ss_test_i = 0;
    int n = 0;
    for (n = 1; n < 70000; n++) { if (top->ss_test_o) break; tick(); }
    top->ss_test_en = 0; top->ss_test = 0;
    return n;
}

static bool load_rom(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); return false; }
    std::vector<uint8_t> d;
    int c;
    while ((c = fgetc(f)) != EOF) d.push_back((uint8_t)c);
    fclose(f);
    top->loading = 1;
    for (int i = 0; i < 8; i++) tick();
    for (uint8_t b : d) {
        top->rom_byte = b; top->rom_stb = 1; tick();
        top->rom_stb = 0; for (int i = 0; i < 5; i++) tick();
    }
    for (int i = 0; i < 64; i++) tick();
    if (!top->loaded) { fprintf(stderr, "loader did not finish\n"); return false; }
    top->loading = 0;
    for (int i = 0; i < 8; i++) tick();
    fprintf(stderr, "loaded %zu bytes, mapper_flags %016llx\n", d.size(), (unsigned long long)top->mapper_flags);
    return true;
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc, argv);
    if (argc < 3) { fprintf(stderr, "usage: %s ROM FRAMES [--pads ...] [--ppm DIR] [--every N]\n", argv[0]); return 2; }
    const char *rom = argv[1];
    int frames = atoi(argv[2]);
    const char *ppm = nullptr;
    int every = 60;
    bool do_measure = false;
    int ssA = -1, ssM = 0; unsigned seed = 1;
    bool nosave = false;
    bool dump_oam = false;
    for (int i = 3; i < argc; i++) {
        if (!strcmp(argv[i], "--pads") && i + 1 < argc) {
            std::string s = argv[++i];
            size_t p = 0;
            while (p < s.size()) {
                size_t e = s.find(',', p); if (e == std::string::npos) e = s.size();
                std::string t = s.substr(p, e - p);
                size_t c = t.find(':');
                if (c != std::string::npos) pads[atoi(t.c_str())] = (int)strtol(t.c_str() + c + 1, nullptr, 16);
                p = e + 1;
            }
        } else if (!strcmp(argv[i], "--ppm") && i + 1 < argc) ppm = argv[++i];
        else if (!strcmp(argv[i], "--every") && i + 1 < argc) every = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--measure")) do_measure = true;
        else if (!strcmp(argv[i], "--nosave")) nosave = true;
        else if (!strcmp(argv[i], "--oam")) dump_oam = true;
        else if (!strcmp(argv[i], "--ss") && i + 3 < argc) { ssA = atoi(argv[++i]); ssM = atoi(argv[++i]); seed = atoi(argv[++i]); }
    }
    top = new Vtb_ss;
    top->clk = 0; top->loading = 0; top->rom_stb = 0; top->pause = 0; top->pad1 = 0;
    top->creg_req = 0; top->stream_stb = 0; top->ss_test = 0; top->ss_test_en = 0;
    top->eval();
    if (!load_rom(rom)) return 1;
    if (dump_oam) {   // run, pause, print the first sprites and PPU regs
        run_frames(frames, nullptr, nullptr, 0);
        pause_now();
        session_open();
        for (int i = 0; i < 64; i += 4) printf("sprite %2d: y %3d tile %02x attr %02x x %3d\n", i / 4,
            creg_rd(0x1400 + i), creg_rd(0x1401 + i), creg_rd(0x1402 + i), creg_rd(0x1403 + i));
        session_close();
        return 0;
    }
    if (do_measure) {
        run_frames(frames, nullptr, nullptr, 0);
        int n = measure();
        printf("chain %d bits (NES + top), %d with tl_nes_ss\n", n, n + 32);
        return 0;
    }
    if (ssA >= 0) {
        quiet = true;
        srand(seed);
        run_frames(ssA, nullptr, nullptr, 0);
        // a random clock inside the next frame
        int skip = rand() % 357000;
        for (int i = 0; i < skip; i++) { top->pad1 = pad_at(frame_no); tick(); int sl = top->scanline, cy = top->cycle; if (sl < 240 && cy < 256) fb[sl][cy] = top->color; if (top->sample != last_sample) { last_sample = top->sample; snd_h = fnv(snd_h, last_sample); } if (sl == 241) break; }
        // H0: snapshot the sim... (Verilator has no snapshot) -- so H0 is a separate run (--ss A M SEED with --nosave)
        if (nosave) {   // H0: the same frames with no pause and no save
            std::vector<FrameOut> h0;
            run_frames(ssM, &h0, nullptr, 0);
            for (int i = 0; i < ssM; i++) printf("h %d %016llx %016llx\n", i, (unsigned long long)h0[i].pic, (unsigned long long)h0[i].snd);
            return 0;
        }
        pause_now();
        State st;
        ss_save(st);
        fprintf(stderr, "saved at frame %d + %d clocks: chain %d bits\n", ssA, skip, st.bits);
        resume_now();
        std::vector<FrameOut> h1, h2;
        run_frames(ssM, &h1, nullptr, 0);
        run_frames(37, nullptr, nullptr, 0);          // play on so everything differs
        pause_now();
        ss_load(st, 6);
        resume_now();
        run_frames(ssM, &h2, ppm, every);
        for (int i = 0; i < ssM; i++) printf("h %d %016llx %016llx\n", i, (unsigned long long)h1[i].pic, (unsigned long long)h1[i].snd);
        int bad = 0;
        for (int i = 0; i < ssM; i++) {
            bool p = h1[i].pic == h2[i].pic, a = h1[i].snd == h2[i].snd;
            if (!p || !a) { if (bad < 10) printf("frame %d (+%d): picture %s, sound %s\n", st.frame_no + i, i, p ? "same" : "DIFFERENT", a ? "same" : "DIFFERENT"); bad++; }
        }
        printf("%s: %d of %d frames differ after the load\n", bad ? "FAIL" : "PASS", bad, ssM);
        return bad ? 1 : 0;
    }
    run_frames(frames, nullptr, ppm, every);
    fprintf(stderr, "%llu clocks\n", (unsigned long long)clocks);
    delete top;
    return 0;
}
