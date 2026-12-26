//! dictgen: merges open-source pinyin data into zword's source dictionary.
//!
//! Inputs (all MIT licensed, see data/SOURCES.md):
//!   --jieba    jieba dict.txt          word, frequency, POS
//!   --chars    pinyin-data pinyin.txt  per-character readings
//!   --phrases  phrase-pinyin-data pinyin.txt / large_pinyin.txt (repeatable)
//!
//! Output (stdout): one entry per line, `text<TAB>syllables<TAB>freq`, where
//! syllables are toneless, space separated, with `v` for ü. The Zig dictionary
//! compiler (tools/dictc) turns this into the binary trie the engine maps.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::io::{self, BufWriter, Write};
use std::process::exit;

/// Keep in sync with core/pinyin.zig.
const SYLLABLES: &str = "a ai an ang ao \
ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu \
pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu \
ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu \
fa fan fang fei fen feng fiao fo fou fu \
da dai dan dang dao de dei den deng di dia dian diao die ding diu dong dou du duan dui dun duo \
ta tai tan tang tao te tei teng ti tian tiao tie ting tong tou tu tuan tui tun tuo \
na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nuan nun nuo nv nve \
la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu lo long lou lu luan lun luo lv lve \
ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo \
ka kai kan kang kao ke kei ken keng kong kou ku kua kuai kuan kuang kui kun kuo \
ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo \
ji jia jian jiang jiao jie jin jing jiong jiu ju juan jue jun \
qi qia qian qiang qiao qie qin qing qiong qiu qu quan que qun \
xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xue xun \
zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu zhua zhuai zhuan zhuang zhui zhun zhuo \
cha chai chan chang chao che chen cheng chi chong chou chu chua chuai chuan chuang chui chun chuo \
sha shai shan shang shao she shei shen sheng shi shou shu shua shuai shuan shuang shui shun shuo \
ra ran rang rao re ren reng ri rong rou ru rua ruan rui run ruo \
za zai zan zang zao ze zei zen zeng zi zong zou zu zuan zui zun zuo \
ca cai can cang cao ce cen ceng ci cong cou cu cuan cui cun cuo \
sa sai san sang sao se sen seng si song sou su suan sui sun suo \
ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun \
wa wai wan wang wei wen weng wo wu \
e ei en eng er o ou";

/// Longest word kept, in characters.
const MAX_WORD_CHARS: usize = 8;

struct Args {
    jieba: String,
    chars: String,
    phrases: Vec<String>,
}

fn parse_args() -> Args {
    let mut jieba = None;
    let mut chars = None;
    let mut phrases = Vec::new();
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        let mut val = || {
            it.next().unwrap_or_else(|| {
                eprintln!("missing value for {a}");
                exit(2)
            })
        };
        match a.as_str() {
            "--jieba" => jieba = Some(val()),
            "--chars" => chars = Some(val()),
            "--phrases" => phrases.push(val()),
            _ => {
                eprintln!("usage: dictgen --jieba FILE --chars FILE [--phrases FILE]...");
                exit(2)
            }
        }
    }
    match (jieba, chars) {
        (Some(jieba), Some(chars)) => Args { jieba, chars, phrases },
        _ => {
            eprintln!("usage: dictgen --jieba FILE --chars FILE [--phrases FILE]...");
            exit(2)
        }
    }
}

fn read(path: &str) -> String {
    fs::read_to_string(path).unwrap_or_else(|e| {
        eprintln!("cannot read {path}: {e}");
        exit(1)
    })
}

/// Converts a toned pinyin syllable (e.g. "lüè") to zword's ASCII form ("lve").
fn strip_tone(s: &str) -> Option<String> {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        let m = match c {
            'a'..='z' => c,
            'ā' | 'á' | 'ǎ' | 'à' => 'a',
            'ē' | 'é' | 'ě' | 'è' | 'ê' => 'e',
            'ī' | 'í' | 'ǐ' | 'ì' => 'i',
            'ō' | 'ó' | 'ǒ' | 'ò' => 'o',
            'ū' | 'ú' | 'ǔ' | 'ù' => 'u',
            'ü' | 'ǖ' | 'ǘ' | 'ǚ' | 'ǜ' => 'v',
            'ń' | 'ň' | 'ǹ' => 'n',
            'ḿ' => 'm',
            'A'..='Z' => c.to_ascii_lowercase(),
            _ => return None,
        };
        out.push(m);
    }
    // j/q/x/y + u is written without the umlaut but means ü.
    Some(out)
}

fn is_cjk(c: char) -> bool {
    matches!(c as u32, 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x3007)
}

fn is_basic_cjk(c: char) -> bool {
    matches!(c as u32, 0x4E00..=0x9FFF | 0x3007)
}

struct Merger {
    valid: HashSet<&'static str>,
    /// char -> readings, most common first
    chars: HashMap<char, Vec<String>>,
    /// phrase -> syllables
    phrases: HashMap<String, Vec<String>>,
    /// (text, syllables) -> freq
    out: BTreeMap<(String, String), u64>,
    skipped: usize,
}

impl Merger {
    fn syllable(&self, toned: &str) -> Option<String> {
        let s = strip_tone(toned)?;
        if self.valid.contains(s.as_str()) {
            Some(s)
        } else {
            None
        }
    }

    fn load_chars(&mut self, text: &str) {
        for line in text.lines() {
            let line = line.split('#').next().unwrap_or("").trim();
            let Some((code, readings)) = line.split_once(':') else { continue };
            let Some(hex) = code.trim().strip_prefix("U+") else { continue };
            let Some(c) = u32::from_str_radix(hex, 16).ok().and_then(char::from_u32) else {
                continue;
            };
            let mut list: Vec<String> = Vec::new();
            for r in readings.split(',') {
                if let Some(s) = self.syllable(r.trim()) {
                    if !list.contains(&s) {
                        list.push(s);
                    }
                }
            }
            if !list.is_empty() {
                self.chars.insert(c, list);
            }
        }
    }

    fn load_phrases(&mut self, text: &str, overwrite: bool) {
        for line in text.lines() {
            let line = line.split('#').next().unwrap_or("").trim();
            let Some((word, py)) = line.split_once(':') else { continue };
            let word = word.trim();
            if word.is_empty() || !word.chars().all(is_cjk) {
                continue;
            }
            let syl: Option<Vec<String>> = py.split_whitespace().map(|s| self.syllable(s)).collect();
            match syl {
                Some(syl) if syl.len() == word.chars().count() => {
                    if overwrite || !self.phrases.contains_key(word) {
                        self.phrases.insert(word.to_string(), syl);
                    }
                }
                _ => self.skipped += 1,
            }
        }
    }

    fn add(&mut self, text: &str, syl: &[String], freq: u64) {
        let key = (text.to_string(), syl.join(" "));
        let e = self.out.entry(key).or_insert(0);
        *e = (*e).max(freq);
    }

    /// Readings for a multi-character word with no phrase entry: the most common
    /// reading of each character.
    fn guess(&self, word: &str) -> Option<Vec<String>> {
        word.chars().map(|c| self.chars.get(&c).map(|r| r[0].clone())).collect()
    }

    fn merge_jieba(&mut self, text: &str) -> HashSet<String> {
        let mut seen = HashSet::new();
        for line in text.lines() {
            let mut parts = line.split_whitespace();
            let (Some(word), Some(freq)) = (parts.next(), parts.next()) else { continue };
            let Ok(freq) = freq.parse::<u64>() else { continue };
            let n = word.chars().count();
            if n == 0 || n > MAX_WORD_CHARS || !word.chars().all(is_cjk) {
                continue;
            }
            seen.insert(word.to_string());
            if n == 1 {
                let c = word.chars().next().unwrap();
                let Some(readings) = self.chars.get(&c).cloned() else {
                    self.skipped += 1;
                    continue;
                };
                for (i, r) in readings.iter().enumerate() {
                    // Secondary readings are rarely what the jieba count measured.
                    let f = if i == 0 { freq } else { (freq / 50).max(1) };
                    self.add(word, std::slice::from_ref(r), f);
                }
            } else if let Some(syl) = self.phrases.get(word).cloned().or_else(|| self.guess(word)) {
                self.add(word, &syl, freq);
            } else {
                self.skipped += 1;
            }
        }
        seen
    }
}

fn main() {
    let args = parse_args();
    let mut m = Merger {
        valid: SYLLABLES.split_whitespace().collect(),
        chars: HashMap::new(),
        phrases: HashMap::new(),
        out: BTreeMap::new(),
        skipped: 0,
    };
    m.load_chars(&read(&args.chars));
    // Earlier --phrases files win over later ones.
    for p in &args.phrases {
        m.load_phrases(&read(p), false);
    }
    let seen = m.merge_jieba(&read(&args.jieba));

    // Phrases jieba does not know: keep them, with the lowest frequency.
    let extra: Vec<(String, Vec<String>)> = m
        .phrases
        .iter()
        .filter(|(w, _)| !seen.contains(*w) && w.chars().count() <= MAX_WORD_CHARS)
        .map(|(w, s)| (w.clone(), s.clone()))
        .collect();
    for (w, s) in extra {
        m.add(&w, &s, 1);
    }
    // Every common character must be typeable, even if jieba never saw it.
    let chars: Vec<(char, Vec<String>)> = m.chars.iter().map(|(c, r)| (*c, r.clone())).collect();
    for (c, readings) in chars {
        if !is_basic_cjk(c) || seen.contains(&c.to_string()) {
            continue;
        }
        let mut buf = [0u8; 4];
        let text = c.encode_utf8(&mut buf).to_string();
        for r in &readings {
            m.add(&text, std::slice::from_ref(r), 1);
        }
    }

    let mut rows: Vec<(&String, &String, u64)> = m.out.iter().map(|((t, s), f)| (t, s, *f)).collect();
    rows.sort_by(|a, b| a.1.cmp(b.1).then(b.2.cmp(&a.2)).then(a.0.cmp(b.0)));

    let stdout = io::stdout();
    let mut w = BufWriter::new(stdout.lock());
    writeln!(w, "# zword source dictionary, generated by tools/dictgen. Do not edit by hand.").unwrap();
    writeln!(w, "# Sources (MIT): jieba dict.txt, mozillazg/pinyin-data, mozillazg/phrase-pinyin-data.").unwrap();
    writeln!(w, "# Format: text<TAB>syllables<TAB>frequency").unwrap();
    for (t, s, f) in &rows {
        writeln!(w, "{t}\t{s}\t{f}").unwrap();
    }
    w.flush().unwrap();
    eprintln!("dictgen: {} entries, {} source lines skipped", rows.len(), m.skipped);
}
