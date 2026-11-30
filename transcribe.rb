#!/usr/bin/env ruby
#
# transcribe.rb: Extract and transcribe pages from War and Peace DJVU text
# Usage: ruby transcribe.rb --page 7 --lines=446-484
#
# Handles:
#   - Extracting raw text from DJVU file using manual line ranges
#   - Cleaning OCR artifacts and headers
#   - Splitting text into sentences per the binding rules
#   - Numbering sentences correctly across pages
#   - Checking the split for rule violations before writing (advisory only)
#   - Writing output to text/page-NNNN.txt
#
# See verify.rb to re-run the rule-violation check (plus an optional
# word-for-word source diff) against an already-written page.

require 'optparse'

DJVU_FILE = 'warpeace01tols_0_djvu.txt'
TEXT_DIR = 'text'

# Reporting verbs used to detect reporting clauses ("she said", "he answered")
REPORTING_VERBS = %w[said asked replied answered continued went added remarked observed
                     exclaimed whispered murmured noted cried shouted laughed responded told
                     called warned concluded recommended explained expressed denied admitted
                     acknowledged suggested]
REPORTING_VERBS_PATTERN = REPORTING_VERBS.join('|')

# Chapter markers survive space normalization in clean_text by being wrapped
# in triple brackets, e.g. "[[[CHAPTER_III]]]"
CHAPTER_MARKER = /\[\[\[CHAPTER_([IVX]+)\]\]\]/

# Sentence splitting rules (as comments for reference), written to the top
# of every transcribed page file.
RULES = [
  "# Quoted utterances are sentences",
  "# Reporting clauses are sentences",
  "# Utterances that end with elipses (...) end the sentence; a terminator immediately followed by an ellipsis (e.g. '!...') keeps the ellipsis attached",
  "# A colon that introduces a new quoted utterance ends the sentence there; other colons (like em-dashes and semicolons) keep a compound sentence as one",
  "# Sentence boundaries follow terminal punctuation otherwise",
  "# Line-end hyphenated words (which might be broken with a ¬ or - character) must be rejoined when transcribing per page.",
  "# Numbering restarts at each chapter start",
  "# Pages start with the first full complete sentence",
  "# See README.md in the source repo for more.",
]

def find_last_sentence_number(filepath)
  # Sentences are formatted as: "123. sentence text"
  # Scanning from the end finds the last sentence number regardless of any
  # chapter-reset markers earlier in the file.
  lines = File.readlines(filepath)
  lines.reverse.each do |line|
    match = line.match(/^(\d+)\./)
    return match[1].to_i if match
  end
  nil
end

def extract_page_text(start_line, end_line)
  # Extract text between specified (1-indexed) line numbers, inclusive.
  lines = File.readlines(DJVU_FILE)
  lines[(start_line - 1)..(end_line - 1)].join
end

# OCR junk, removed as [pattern, replacement, message]: stray < / > marks, and
# a dash between a sentence's end and its closing quote. The latter is the
# printed trailing-off dash ('And Lise, your wife?-----', page 10); at the end
# of a sentence it carries no spoken content, so it's dropped. If one turns
# up mid-sentence, that needs a decision of its own.
OCR_NOISE = [
  [/([.!?,])\s+[-–]\s+(?=')/, '\1', 'stray "-" before a closing quote'],
  [/\s*[<>]\s*/, ' ', 'stray "<" or ">" character'],
].freeze

# Known OCR misreads of this book's French, auto-corrected. Each is a
# plausible English word, so a spell-check would never catch them.
OCR_FIXES = [
  [/\bdue (?=d')/, 'duc ', '"due d\'..." is "duc d\'..." (OCR reads c as e)'],
  [/\bMile\.(?= [A-Z])/, 'Mlle.', '"Mile." is "Mlle." (OCR drops an l)'],
  [/\bMmc\./, 'Mme.', '"Mmc." is "Mme."'],
].freeze

# Real hyphenated words that the line-end hyphen rejoin below would otherwise
# collapse (the OCR gives "aide-de-" / "camp"; the book never prints "today").
KNOWN_HYPHENATED = %w[aide-de-camp to-day to-night to-morrow].freeze

def apply_ocr_fixes(text)
  # Returns [fixed_text, notes], where notes lists each correction made
  # (with a count) so the caller can warn about it. Advisory, never fatal.
  text = text.dup
  notes = []
  (OCR_NOISE + OCR_FIXES).each do |pattern, replacement, message|
    count = text.scan(pattern).size
    next if count.zero?

    text.gsub!(pattern, replacement)
    notes << "fixed #{count}x: #{message}"
  end
  [text.gsub(/ {2,}/, ' '), notes]
end

def restore_known_hyphens(text)
  KNOWN_HYPHENATED.each do |compound|
    parts = compound.split('-')
    (1...parts.length).each do |i|
      # The rejoin drops the hyphen at the line break; try each position.
      collapsed = parts[0...i].join('-') + parts[i..-1].join('-')
      text = text.gsub(/\b#{Regexp.escape(collapsed)}\b/i) { |m| compound.sub(/\A./) { m[0] } }
    end
  end
  text
end

def clean_text(raw_text)
  normalize_text(raw_text).then { |text| apply_ocr_fixes(text).first }
end

def normalize_text(raw_text)
  text = raw_text.dup

  # Remove WAR AND PEACE headers (with optional page numbers)
  text.gsub!(/^WAR\s*AND\s*PEACE.*?$/i, '')

  # Remove standalone page numbers (just digits on a line)
  text.gsub!(/^\s*\d+\s*$/, '')

  # Preserve chapter markers with unique delimiters that survive space
  # normalization: convert standalone Roman numerals to bracket format.
  text.gsub!(/\n\s*([IVX]+)\s*\n/) { " [[[CHAPTER_#{$1}]]] " }

  # Skip leading sentence fragment: find first complete sentence
  # (i.e., skip everything up to and including the first period/!/?).
  # Don't strip if the text starts with a quote — that means we're already
  # at the start of a complete quoted sentence (e.g. "'Why, you! ...").
  text.sub!(/^[^.!?]*?[.!?]\s+/, '') unless text.match?(/\A['"'"‘’“”]/)

  # Normalize Unicode quotes to ASCII (curly single/double quotes -> ' and ")
  text.gsub!(/[\u{2018}\u{2019}\u{201A}\u{201B}]/, "'")
  text.gsub!(/[\u{201C}\u{201D}\u{201E}\u{201F}]/, '"')

  # Normalize multiple spaces to single space
  text.gsub!(/\s+/, ' ')

  # Rejoin hyphenated word breaks: "word¬" or "word-" at line breaks.
  # The ¬ character (logical not, U+00AC) is how the OCR renders hyphenation.
  text.gsub!(/(\w)¬\s*/, '\1')
  text.gsub!(/(\w)-\s+/, '\1')
  text = restore_known_hyphens(text)

  text.strip
end

def fix_quotes_and_reporting_clauses(sentences)
  # Second pass: split "'...,' said X" style sentences into a quote sentence
  # and a separate reporting-clause sentence.
  sentences.flat_map do |sentence|
    next [sentence] if sentence.match?(/^__CHAPTER_/)

    match = sentence.match(/^(['"])(.*?\1)([,;.]?\s*)(#{REPORTING_VERBS_PATTERN})(.*)$/i)
    next [sentence] unless match

    opening_quote, quoted_text, _quote_end, verb, rest = match.captures
    quote_sentence = opening_quote + quoted_text
    reporting_sentence = (verb + rest).strip

    [quote_sentence, reporting_sentence]
  end
end

def roman_to_arabic(roman)
  values = { 'I' => 1, 'V' => 5, 'X' => 10, 'L' => 50, 'C' => 100, 'D' => 500, 'M' => 1000 }
  result = 0
  prev_value = 0

  roman.upcase.each_char.reverse_each do |char|
    value = values[char]
    return nil unless value

    result += value < prev_value ? -value : value
    prev_value = value
  end

  result > 0 ? result : nil
end

def chapter_marker_at(text, pos)
  # Returns [chapter_number, marker_length] if a chapter marker starts at
  # pos, otherwise nil.
  match = text[pos..-1].match(/\A#{CHAPTER_MARKER}/)
  return nil unless match

  chapter_num = roman_to_arabic(match[1])
  return nil unless chapter_num

  [chapter_num, match[0].length]
end

def contraction_apostrophe?(text, pos)
  # True if the apostrophe/quote char at pos is inside a word (a contraction
  # like "it's" or "don't"), not a genuine opening/closing quote.
  return false unless pos > 0 && pos < text.length - 1

  text[pos - 1].match?(/\w/) && text[pos + 1].match?(/\w/)
end

def consume_chapter_marker(sentences, text, pos)
  # If a chapter marker starts at pos, append its sentinel to sentences and
  # return the new position (past the marker and any trailing space).
  # Returns nil if no marker is present.
  chapter_num, marker_length = chapter_marker_at(text, pos)
  return nil unless chapter_num

  sentences << "__CHAPTER_#{chapter_num}__"
  pos += marker_length
  pos += 1 while pos < text.length && text[pos] == ' '
  pos
end

def absorb_trailing_ellipsis(text, pos)
  # If pos is immediately followed (possibly with one space) by an ellipsis,
  # advance past it and return the new position.  Keeps "you!..." together
  # rather than splitting the ellipsis off as its own standalone sentence.
  peek = pos
  peek += 1 while peek < text.length && text[peek] == ' '
  if (elen = ellipsis_length_at(text, peek))
    peek + elen
  else
    pos
  end
end

def absorb_immediate_close(text, pos, quote_char, already_closed)
  # After a quote-scan segment breaks (on an ellipsis or other terminal
  # punctuation), check whether the quote's closing mark sits right there
  # with nothing but more trailing punctuation in between (e.g. an
  # ellipsis running right up to the close: ". . .'"). If so, absorb it
  # into this segment instead of leaving it to a separate, quote-less
  # continuation.
  return [pos, already_closed] if already_closed

  peek = pos
  peek += 1 while peek < text.length && text[peek].match?(/[.!?,;]/)
  return [pos, already_closed] unless peek < text.length && text[peek] == quote_char
  return [pos, already_closed] if quote_char == "'" && contraction_apostrophe?(text, peek)

  [peek + 1, true]
end

def consume_quote(sentences, text, pos)
  # Handles a quoted utterance starting at pos, optionally followed by a
  # reporting clause ("she said", "he answered"). Returns the new position.
  #
  # A quote can run across more than one sentence before it closes (e.g.
  # two questions asked in a row before the speaker pauses - page-6
  # precedent: "'You don't know Abbe Morio? He's a very interesting
  # man,'"). Terminal punctuation splits those off as their own sentences
  # just like plain text; only the segment that actually reaches the
  # closing quote mark keeps it.
  quote_char = text[pos]
  quote_start = pos
  pos += 1
  closed = false

  while pos < text.length
    if text[pos] == quote_char
      # A contraction apostrophe (e.g. "don't") inside the quoted text
      # isn't the closing quote - keep scanning past it.
      if quote_char == "'" && contraction_apostrophe?(text, pos)
        pos += 1
        next
      end
      pos += 1
      closed = true
      break
    end

    if (ellipsis_len = ellipsis_length_at(text, pos))
      pos += ellipsis_len
      break
    end

    if sentence_end_punct?(text, pos)
      pos += 1
      pos = absorb_trailing_ellipsis(text, pos)
      break
    end

    pos += 1
  end

  pos, closed = absorb_immediate_close(text, pos, quote_char, closed)
  quote_sentence = text[quote_start...pos].strip

  unless closed
    sentences << quote_sentence if quote_sentence.length > 0
    # The quote is still open - the next segment is a continuation of the
    # same quoted utterance, so it doesn't get its own opening quote mark.
    return consume_quote_continuation(sentences, text, pos, quote_char)
  end

  finish_quote(sentences, quote_sentence, text, pos)
end

def consume_quote_continuation(sentences, text, pos, quote_char)
  # Consumes the next segment of an already-open quote (see consume_quote)
  # - no leading quote mark, since we're continuing inside one. Splits at
  # terminal punctuation same as consume_quote, and recurses if the quote
  # still hasn't closed by the end of this segment.
  seg_start = pos
  closed = false

  while pos < text.length
    if text[pos] == quote_char
      if quote_char == "'" && contraction_apostrophe?(text, pos)
        pos += 1
        next
      end
      pos += 1
      closed = true
      break
    end

    if (ellipsis_len = ellipsis_length_at(text, pos))
      pos += ellipsis_len
      break
    end

    if sentence_end_punct?(text, pos)
      pos += 1
      pos = absorb_trailing_ellipsis(text, pos)
      break
    end

    pos += 1
  end

  pos, closed = absorb_immediate_close(text, pos, quote_char, closed)
  segment = text[seg_start...pos].strip

  unless closed
    sentences << segment if segment.length > 0
    return pos < text.length ? consume_quote_continuation(sentences, text, pos, quote_char) : pos
  end

  finish_quote(sentences, segment, text, pos)
end

def finish_quote(sentences, quote_sentence, text, pos)
  # Common tail for consume_quote/consume_quote_continuation once a quote
  # has actually closed: look ahead for a reporting clause and split it
  # off as its own sentence, otherwise just record the quote.
  temp_pos = pos
  temp_pos += 1 while temp_pos < text.length && text[temp_pos].match?(/\s/)

  if temp_pos < text.length && text[temp_pos..-1].match?(/^(#{REPORTING_VERBS_PATTERN})\b/i)
    sentences << quote_sentence
    pos = temp_pos

    clause_start = pos
    while pos < text.length
      if terminal_punct?(text, pos)
        pos += 1
        break
      end

      # A reporting clause that ends in a comma and is followed by an opening
      # quote interrupts the utterance ('Andre,' / said his wife, / 'the
      # vicomte...'); the clause ends here and the quote is its own sentence.
      if text[pos].match?(/['"]/) && !contraction_apostrophe?(text, pos) &&
         text[clause_start...pos].match?(/,\s*\z/)
        break
      end
      pos += 1
    end

    clause_sentence = text[clause_start...pos].strip
    sentences << clause_sentence if clause_sentence.length > 0
    return pos
  end

  sentences << quote_sentence if quote_sentence.length > 0
  pos
end

def ellipsis_end?(text, pos)
  # Matches both "..." and the OCR's spaced ". . ." rendering, ending at pos.
  (pos >= 2 && text[pos - 2..pos] == '...') ||
    (pos >= 4 && text[pos - 4..pos].match?(/\. \. \.$/))
end

def ellipsis_length_at(text, pos)
  # Forward-looking version of ellipsis_end?, for scanners (like the quote
  # scanners above) that need to consume a whole "..." / ". . ." as one
  # unit rather than stopping at its first dot. Returns the match length,
  # or nil if no ellipsis starts at pos.
  match = text[pos..-1].match(/\A(?:\.\s*){3}/)
  match && match[0].length
end

def colon_introducing_quote?(text, pos)
  # A colon only terminates a sentence when it introduces a new quoted
  # utterance (page-4/page-8 precedent: "...begin: 'I often think...'").
  # A colon used as a plain connective inside a compound sentence stays
  # joined, like a semicolon or dash (page-7 precedent, sentence 58:
  # "...addressing him: now he detained..." is never split).
  return false unless text[pos] == ':'

  lookahead = pos + 1
  lookahead += 1 while lookahead < text.length && text[lookahead] == ' '
  lookahead < text.length && text[lookahead].match?(/['"]/)
end

def abbreviation_period?(text, pos)
  # True if the period at pos belongs to an abbreviation like "Mlle." or
  # "M. Pierre" (see SPLIT_ABBREVIATIONS), so it doesn't end the sentence.
  return false unless text[pos] == '.'

  text[0...pos].match?(/(?:\A|[^A-Za-z])(?:#{SPLIT_ABBREVIATIONS.join('|')}|M)\z/)
end

def dash_continues?(text, pos)
  # A "?" or "!" followed by a dash doesn't end the sentence: the dash
  # carries it on, like a semicolon (page 10: "'The means? — the balance of
  # power in Europe and the rights of the people,'").
  return false unless text[pos].match?(/[!?]/)

  lookahead = pos + 1
  lookahead += 1 while lookahead < text.length && text[lookahead] == ' '
  lookahead < text.length && text[lookahead].match?(/[—–]/)
end

def sentence_end_punct?(text, pos)
  text[pos].match?(/[.!?]/) && !abbreviation_period?(text, pos) && !dash_continues?(text, pos)
end

def terminal_punct?(text, pos)
  sentence_end_punct?(text, pos) || colon_introducing_quote?(text, pos)
end

def consume_plain_sentence(sentences, text, pos)
  # Consumes a non-quoted sentence starting at pos, stopping at terminal
  # punctuation, an ellipsis, or an embedded chapter marker. Returns the new
  # position.
  sent_start = pos

  while pos < text.length
    chapter_num, marker_length = chapter_marker_at(text, pos)
    if chapter_num
      sentence = text[sent_start...pos].strip
      sentences << sentence if sentence.length > 0
      sentences << "__CHAPTER_#{chapter_num}__"

      pos += marker_length
      pos += 1 while pos < text.length && text[pos].match?(/\s/)
      return pos
    end

    if ellipsis_end?(text, pos)
      pos += 1
      break
    end

    # Terminal punctuation, including a colon that introduces a new quote
    # (see colon_introducing_quote?); a plain connective colon stays part
    # of a compound sentence.
    if terminal_punct?(text, pos)
      pos += 1
      break
    end

    pos += 1
  end

  sentence = text[sent_start...pos].strip
  sentences << sentence if sentence.length > 0
  pos
end

def split_into_sentences(text)
  sentences = []
  pos = 0

  while pos < text.length
    pos += 1 while pos < text.length && text[pos].match?(/\s/)
    break if pos >= text.length

    new_pos = consume_chapter_marker(sentences, text, pos)
    if new_pos
      pos = new_pos
      next
    end

    if text[pos] == "'" || text[pos] == '"'
      # Contractions ("it's", "don't") and stray apostrophes preceding a
      # chapter marker aren't real quotes - treat them as plain text.
      if text[pos] == "'" && contraction_apostrophe?(text, pos)
        pos += 1
        next
      end

      if text[pos] == "'"
        lookahead = pos + 1
        lookahead += 1 while lookahead < text.length && text[lookahead] == ' '
        if lookahead < text.length && text[lookahead..-1].start_with?('[[[CHAPTER')
          pos += 1
          next
        end
      end

      pos = consume_quote(sentences, text, pos)
      next
    end

    pos = consume_plain_sentence(sentences, text, pos)
  end

  sentences.reject(&:empty?)
end

# Abbreviations whose trailing period is not a sentence end. A sentence
# that ends in one of these was almost certainly split in the wrong place.
SPLIT_ABBREVIATIONS = %w[Mlle Mlles Mme Mmes Mr Mrs Messrs Dr St Mons Gen Col Capt Lieut Prof]
SPLIT_ABBREVIATION_PATTERN = /\b(?:#{SPLIT_ABBREVIATIONS.join('|')})\.\z/

# Known OCR misreads of this book's French, as [pattern, message]. Each is
# a plausible English word, so a spell-check would never catch them.
OCR_SUSPECTS = [
  [/\bdue (?=d')/, '"due d\'..." is probably "duc d\'..." (OCR reads c as e)'],
  [/\bMile\.(?=\s|\z)/, '"Mile." is probably "Mlle." (OCR drops an l)'],
  [/\bMmc\./, '"Mmc." is probably "Mme."'],
].freeze

def suspect_sentence_break(text, next_text)
  # Returns a message if text/next_text look like one sentence that got cut
  # in two at a period that wasn't a sentence end (e.g. "...the actress,
  # Mlle." / "Georges, and that there he met..."), otherwise nil.
  return nil unless next_text

  if text.match?(SPLIT_ABBREVIATION_PATTERN)
    return 'ends in an abbreviation, so the next sentence is probably its continuation'
  end

  # A short capitalized word + period followed by "Name, ..." is the shape
  # of a misread abbreviation (a "Mlle." read as "Mile." escapes the list above).
  if text.match?(/\b[A-Z][a-z]{1,3}\.\z/) && next_text.match?(/\A[A-Z][a-z]+,/)
    return 'ends in a short capitalized word and the next sentence opens "Word," - possibly a misread abbreviation'
  end

  # Only a reporting clause ("said the prince") or the rest of an open
  # quote starts lowercase, so skip anything quote-adjacent or reporting.
  if next_text.match?(/\A[a-z]/) &&
     !text.match?(/\A['"‘“]|['"’”]\z/) &&
     (next_text.split.first(4) & REPORTING_VERBS).empty?
    return 'is followed by a sentence that starts lowercase'
  end

  nil
end

def curly_quote_warning(sentence)
  return nil unless sentence =~ /[‘’“”]/
  "contains a curly quote/apostrophe (should be straightened to ' or \")"
end

def idempotent_resplit(texts)
  # Re-runs the actual splitter on a run of already-split sentence texts
  # (joined back into one string) and returns what it produces. A split
  # that already satisfies the current rules is a fixed point of this
  # process; one that doesn't (a merged sentence, a quote fused with its
  # reporting clause - the shapes of bug that slipped through on page 8)
  # comes back different. This is more reliable than inspecting each
  # sentence in isolation, since a single quoted utterance can legitimately
  # span several numbered sentences (see text/page-0001.txt sentences 1-4).
  reconstructed = texts.join(' ')
  split = split_into_sentences(reconstructed)
  fix_quotes_and_reporting_clauses(split).reject { |s| s.match?(/^__CHAPTER_/) }
end

def check_sentence_run(texts)
  # Runs the idempotency + style checks over one chapter-numbered run of a
  # page's sentences and returns problems found. Non-blocking - for a
  # human to eyeball, same as the existing "eyeball it for errors" pass.
  problems = []

  resplit = idempotent_resplit(texts)
  if resplit != texts
    problems << [:resplit_mismatch, texts, resplit]
  end

  texts.each_with_index do |text, i|
    warning = curly_quote_warning(text)
    problems << [:style, i, text, warning] if warning

    OCR_SUSPECTS.each do |pattern, message|
      problems << [:style, i, text, message] if text.match?(pattern)
    end

    break_warning = suspect_sentence_break(text, texts[i + 1])
    problems << [:style, i, text, "possible bad sentence split: #{break_warning}"] if break_warning
  end

  problems
end

def print_check_problems(problems, start_num)
  problems.each do |problem|
    case problem[0]
    when :resplit_mismatch
      _, original, resplit = problem
      puts "[!] Re-splitting these sentences produced a different result - check for a rule violation (merged sentences, or a quote fused with a reporting clause):"
      puts "    had:  #{original.inspect}"
      puts "    want: #{resplit.inspect}"
    when :style
      _, offset, text, warning = problem
      puts "[!] Sentence #{start_num + offset}: #{warning}"
      puts "    #{text}"
    end
  end
end

def transcribe_page(page_num, start_line, end_line)
  puts "[*] PASS 1: Extracting and cleaning page #{page_num}"
  raw_text = extract_page_text(start_line, end_line)
  clean, ocr_notes = apply_ocr_fixes(normalize_text(raw_text))
  ocr_notes.each { |note| puts "[!] OCR cleanup #{note}" }
  sentences = split_into_sentences(clean)
  puts "[*] Split into #{sentences.count} sentences"

  puts "[*] PASS 2: Splitting quotes and reporting clauses"
  fixed_sentences = fix_quotes_and_reporting_clauses(sentences)
  if fixed_sentences.count != sentences.count
    puts "[*] Split #{fixed_sentences.count - sentences.count} additional sentences"
  end

  start_num = 1
  if page_num > 1
    prev_page_file = File.join(TEXT_DIR, sprintf("page-%04d.txt", page_num - 1))
    if File.exist?(prev_page_file)
      prev_last_sentence = find_last_sentence_number(prev_page_file)
      if prev_last_sentence
        start_num = prev_last_sentence + 1
        puts "[*] Continuing from page #{page_num - 1} (last sentence: #{prev_last_sentence})"
      end
    end
  end

  puts "[*] PASS 3: Checking for rule violations"
  any_problems = false
  run = []
  run_start_num = start_num
  fixed_sentences.each do |sentence|
    if sentence.match?(/^__CHAPTER_\d+__$/)
      problems = check_sentence_run(run)
      any_problems ||= !problems.empty?
      print_check_problems(problems, run_start_num)
      run = []
      run_start_num = 1
      next
    end
    run << sentence
  end
  problems = check_sentence_run(run)
  any_problems ||= !problems.empty?
  print_check_problems(problems, run_start_num)
  puts "[*] No issues found" unless any_problems

  output_file = File.join(TEXT_DIR, sprintf("page-%04d.txt", page_num))
  chapter_num = nil

  puts "[*] Writing #{output_file}"
  File.open(output_file, 'w') do |f|
    RULES.each { |rule| f.puts rule }
    f.puts

    sentence_num = start_num
    fixed_sentences.each do |sentence|
      if sentence.match?(/^__CHAPTER_\d+__$/)
        chapter_num = sentence.match(/\d+/)[0].to_i
        f.puts "# Chapter #{chapter_num}"
        sentence_num = 1
      else
        f.puts "#{sentence_num}. #{sentence}"
        sentence_num += 1
      end
    end
  end

  actual_sentences = fixed_sentences.reject { |s| s.match?(/^__CHAPTER_/) }

  puts "[+] Done! Page #{page_num} transcribed, more or less. Eyeball it for errors!"
  if chapter_num
    puts "    Contains Chapter #{chapter_num} (restarted numbering)"
    puts "    Final chapter sentence count: #{actual_sentences.count}"
  else
    puts "    Final: Sentences #{start_num}-#{start_num + actual_sentences.count - 1}"
  end
end

if __FILE__ == $PROGRAM_NAME
  page_num = nil
  start_line = nil
  end_line = nil

  OptionParser.new do |opts|
    opts.on('--page NUM', Integer, 'Page number to transcribe') do |num|
      page_num = num
    end
    opts.on('--lines RANGE', 'Line range (e.g., 446-484)') do |range|
      start_str, end_str = range.split('-')
      abort "Invalid --lines range: #{range}" unless start_str && end_str
      start_line = start_str.to_i
      end_line = end_str.to_i
    end
  end.parse!

  if page_num.nil? || start_line.nil? || end_line.nil?
    abort "Usage: ruby transcribe.rb --page NUM --lines=START-END\n" \
          "       Example: ruby transcribe.rb --page 7 --lines=446-484"
  end

  transcribe_page(page_num, start_line, end_line)
end
