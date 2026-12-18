import io.github.fadhil_sabar.tulis.storage.*
import java.io.File
import java.util.Base64
import org.json.JSONObject

fun main(args: Array<String>) {
    val root = File(args[0])
    val fixtures = File("Tests/TulisCoreTests/Fixtures")
    val source = root.resolve("android")
    val png = Base64.getDecoder().decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )
    val name = "img_" + ImageRefs.sha1Hex(png) + ".png"
    val fixture = fixtures.resolve("paged_v2_page_0.bin").inputStream().use(RawPageCodec::read)
    val image = RawImage(name, 200f, 300f, 40f, 30f, 15f)
    val page = fixture.copy(images = listOf(image))
    if (args[1] == "pack") {
        check(source.mkdir())
        val meta = JSONObject(fixtures.resolve("paged_v2_meta.json").readText())
            .put("pageCount", 2).put("orientation", "LANDSCAPE")
        source.resolve("meta.json").writeText(meta.toString())
        source.resolve(name).writeBytes(png)
        listOf(fixture, page).forEachIndexed { i, content ->
            source.resolve("page_$i.bin").outputStream().use { RawPageCodec.write(it, content) }
        }
        NotebookArchive.pack(source, listOf("f1" to "Kuliah"), "interop", root.resolve("android.tulis"))
        println("Kotlin Android menulis halaman v2 dan v3")
        return
    }
    val result = root.resolve("hasil")
    val summary = NotebookArchive.unpack(root.resolve("ios.tulis"), result)
    check(summary is NotebookArchive.UnpackResult.Ok) {
        (summary as NotebookArchive.UnpackResult.Fail).reason
    }
    check(summary.pageCount == 3 && summary.title == "Kuliah 📝")
    check(summary.hash == NotebookArchive.contentHash(result))
    check(result.resolve(name).readBytes().contentEquals(png))
    fun read(index: Int) = result.resolve("page_$index.bin").inputStream().use(RawPageCodec::read)
    check(read(0) == fixture)
    check(read(1) == page.copy(images = listOf(image.copy(cx = 220f, rotationDeg = 90f))))
    check(read(2) == RawPage(texts = listOf(RawText(10f, 15f, 24f, -1, 220f, "Uji iOS\n数学"))))
    println("Kotlin Android membaca arsip Swift. Hash, tinta, teks Unicode, urutan halaman, transformasi dan byte PNG cocok.")
}
