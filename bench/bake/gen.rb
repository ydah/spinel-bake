# Writes the data of the examples. Usage: ruby gen.rb [WORDS] [ROWS] [SECTIONS]
words = (ARGV[0] || 10_000).to_i
rows = (ARGV[1] || 100_000).to_i
sections = (ARGV[2] || 1_000).to_i
dir = __dir__

def word(i) = "w#{(i * 2_654_435_761 % 4_294_967_296).to_s(36)}"

Dir.mkdir("#{dir}/dict/data") unless Dir.exist?("#{dir}/dict/data")
File.write("#{dir}/dict/data/words.txt", (["w0"] + (1...words).map { |i| word(i) }).join("\n") + "\n")
Dir.mkdir("#{dir}/table/data") unless Dir.exist?("#{dir}/table/data")
File.write("#{dir}/table/data/table.txt",
           rows.times.map { |i| "#{i * 37 % 1000} #{Math.sin(i / 100.0).round(9)}" }.join("\n") + "\n")
Dir.mkdir("#{dir}/config/data") unless Dir.exist?("#{dir}/config/data")
File.write("#{dir}/config/data/app.conf", sections.times.map do |s|
  "[section#{s}]\n" + 10.times.map { |k| "key#{k} = value #{s}.#{k}" }.join("\n") + "\n"
end.join("\n"))
