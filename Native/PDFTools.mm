#import "PDFTools.h"
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <algorithm>
#include <map>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFAcroFormDocumentHelper.hh>
#include <qpdf/QPDFPageObjectHelper.hh>
#include <qpdf/QPDFWriter.hh>
#include <set>
#include <stdexcept>

using Object = QPDFObjectHandle;

static void readPDF(QPDF &pdf, NSData *bytes) {
    pdf.setSuppressWarnings(true);
    pdf.setAttemptRecovery(false);
    pdf.processMemoryFile("PDF", static_cast<char const *>(bytes.bytes), bytes.length);
    if (pdf.isEncrypted() || pdf.anyWarnings())
        throw std::runtime_error("unsupported input");
}

static NSData *writePDF(QPDF &pdf, NSString *password) {
    QPDFWriter writer(pdf);
    writer.setOutputMemory();
    writer.setPreserveEncryption(false);
    writer.setObjectStreamMode(qpdf_o_generate);
    writer.setRecompressFlate(true);
    if (password.length) {
        NSString *owner = NSUUID.UUID.UUIDString;
        writer.setR6EncryptionParameters(password.UTF8String, owner.UTF8String, true, true, true, true, true,
                                         true, qpdf_r3p_full, true);
    }
    writer.write();
    if (pdf.anyWarnings())
        return nil;
    auto buffer = writer.getBufferSharedPointer();
    return [NSData dataWithBytes:buffer->getBuffer() length:buffer->getSize()];
}

// The ordinary preparation and assembly paths still reject all encrypted inputs.
// qpdf authenticates the password but leaves enforcement of permissions to the app.
NSData *PFUnlockedCopy(NSData *input, NSString *password) {
    try {
        QPDF pdf;
        pdf.setSuppressWarnings(true);
        pdf.setAttemptRecovery(false);
        pdf.processMemoryFile("PDF", static_cast<char const *>(input.bytes), input.length, password.UTF8String);
        if (!password.length || !pdf.isEncrypted() || pdf.anyWarnings())
            return nil;
        if (!pdf.ownerPasswordMatched() &&
            !(pdf.userPasswordMatched() && pdf.allowExtractAll() && pdf.allowPrintHighRes() &&
              pdf.allowModifyAll() && pdf.allowAccessibility()))
            return nil;
        return writePDF(pdf, @"");
    } catch (...) {
        return nil;
    }
}

// Only convert plain image streams. Leave masks, ICC profiles, decode arrays and vector content alone.
static void compressImage(Object image, NSInteger preset) {
    auto dict = image.getDict();
    for (auto key : {"/BitsPerComponent", "/Width", "/Height"})
        if (!dict.getKey(key).isInteger())
            return;
    auto supported = [](Object f) {
        static const std::set<std::string> filters = {"/ASCII85Decode",   "/ASCIIHexDecode", "/FlateDecode",
                                                      "/RunLengthDecode", "/DCTDecode",      "/LZWDecode"};
        return f.isName() && filters.count(f.getName()) != 0;
    };
    auto filter = dict.getKey("/Filter");
    if (filter.isArray()) {
        for (auto entry : filter.getArrayAsVector())
            if (!supported(entry))
                return;
    } else if (!filter.isNull() && !supported(filter))
        return;
    auto space = dict.getKey("/ColorSpace");
    int channels = space.isNameAndEquals("/DeviceRGB") ? 3 : space.isNameAndEquals("/DeviceGray") ? 1 : 0;
    if (!channels || dict.hasKey("/Mask") || dict.hasKey("/SMask") || dict.hasKey("/Decode") ||
        dict.hasKey("/ImageMask") || dict.getKey("/BitsPerComponent").getIntValue() != 8)
        return;
    auto w = dict.getKey("/Width").getIntValue(), h = dict.getKey("/Height").getIntValue();
    if (w < 80 || h < 80 || w > 12000 || h > 12000 || w * h > 32000000)
        return;
    auto raw = image.getRawStreamData();
    std::shared_ptr<Buffer> decoded;
    try {
        decoded = image.getStreamData(qpdf_dl_all);
    } catch (std::exception const &) {
        return;
    }
    if (decoded->getSize() != size_t(w * h * channels))
        return;
    CGColorSpaceRef color = channels == 3 ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray();
    auto provider = CGDataProviderCreateWithData(nullptr, decoded->getBuffer(), decoded->getSize(), nullptr);
    auto bitmap = CGImageCreate(w, h, 8, 8 * channels, w * channels, color, kCGImageAlphaNone, provider,
                                nullptr, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(color);
    CGDataProviderRelease(provider);
    if (!bitmap)
        return;
    NSMutableData *jpeg = [NSMutableData data];
    auto destination =
        CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpeg, CFSTR("public.jpeg"), 1, nullptr);
    if (destination) {
        NSDictionary *options = @{
            (__bridge NSString *)kCGImageDestinationLossyCompressionQuality : @(preset == 1 ? 0.8 : 0.48),
            (__bridge NSString *)kCGImageDestinationImageMaxPixelSize : @(preset == 1 ? 2200 : 1400)
        };
        CGImageDestinationAddImage(destination, bitmap, (__bridge CFDictionaryRef)options);
        if (!CGImageDestinationFinalize(destination))
            jpeg = nil;
        CFRelease(destination);
    }
    CGImageRelease(bitmap);
    if (jpeg.length == 0 || jpeg.length >= raw->getSize())
        return;
    auto src = CGImageSourceCreateWithData((__bridge CFDataRef)jpeg, nullptr);
    if (!src)
        return;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, nullptr));
    CFRelease(src);
    NSNumber *width = props[(__bridge NSString *)kCGImagePropertyPixelWidth];
    NSNumber *height = props[(__bridge NSString *)kCGImagePropertyPixelHeight];
    if (!width || !height)
        return;
    dict.replaceKey("/Width", Object::newInteger(width.longLongValue));
    dict.replaceKey("/Height", Object::newInteger(height.longLongValue));
    image.replaceStreamData(std::string(static_cast<char const *>(jpeg.bytes), jpeg.length),
                            Object::newName("/DCTDecode"), Object::newNull());
}

NSData *PFPrepare(NSData *input, NSInteger preset, NSString *password) {
    try {
        QPDF pdf;
        readPDF(pdf, input);
        std::set<QPDFObjGen> seen;
        if (preset)
            for (auto page : pdf.getAllPages()) {
                QPDFPageObjectHelper(page).forEachImage(true,
                                                        [&](Object &image, Object &, std::string const &) {
                                                            if (seen.insert(image.getObjGen()).second) {
                                                                @autoreleasepool {
                                                                    compressImage(image, preset);
                                                                }
                                                            }
                                                        });
            }
        return writePDF(pdf, password);
    } catch (...) {
        return nil;
    }
}

NSData *PFAssemble(NSArray<NSData *> *sources, NSArray<NSArray<NSNumber *> *> *pages,
                   NSArray<NSString *> *labels) {
    try {
        std::vector<std::unique_ptr<QPDF>> inputs;
        std::vector<std::unique_ptr<QPDFAcroFormDocumentHelper>> forms;
        for (NSData *source in sources) {
            auto pdf = std::make_unique<QPDF>();
            readPDF(*pdf, source);
            pdf->pushInheritedAttributesToPage();
            forms.emplace_back(std::make_unique<QPDFAcroFormDocumentHelper>(*pdf));
            inputs.emplace_back(std::move(pdf));
        }
        QPDF out;
        out.emptyPDF();
        QPDFAcroFormDocumentHelper target(out);
        auto outline = out.makeIndirectObject(Object::newDictionary());
        Object last;
        int count = 0;
        // Transform one source's widgets together, so fields spanning pages keep a single parent.
        // Another occurrence of a page starts an independent copy of the field tree.
        using Key = std::pair<NSUInteger, NSUInteger>;
        std::map<Key, NSUInteger> occurrences;
        std::map<Key, std::vector<std::pair<Object, Object>>> groups;
        for (NSUInteger i = 0; i < pages.count; ++i) {
            auto recipe = pages[i];
            if (recipe.count != 4)
                return nil;
            auto src = recipe[0].unsignedIntegerValue;
            auto from = inputs.at(src)->getAllPages().at(recipe[1].unsignedIntegerValue);
            auto occurrence = occurrences[{src, recipe[1].unsignedIntegerValue}]++;
            auto inputPage = occurrence ? inputs.at(src)->makeIndirectObject(from.shallowCopy()) : from;
            out.addPage(inputPage, false);
            auto copy = out.getAllPages().back();
            copy.removeKey("/Annots");
            groups[{src, occurrence}].emplace_back(from, copy);
            QPDFPageObjectHelper helper(copy);
            helper.rotatePage(recipe[2].intValue, true);
            double inset = recipe[3].doubleValue;
            if (inset > 0) {
                auto r = helper.getCropBox().getArrayAsRectangle();
                auto m = helper.getMediaBox().getArrayAsRectangle();
                if (r.urx < r.llx)
                    std::swap(r.urx, r.llx);
                if (r.ury < r.lly)
                    std::swap(r.ury, r.lly);
                r.llx = std::max(r.llx, std::min(m.llx, m.urx));
                r.lly = std::max(r.lly, std::min(m.lly, m.ury));
                r.urx = std::min(r.urx, std::max(m.llx, m.urx));
                r.ury = std::min(r.ury, std::max(m.lly, m.ury));
                if (r.urx - r.llx <= 2 * inset || r.ury - r.lly <= 2 * inset)
                    return nil;
                copy.replaceKey("/CropBox", Object::newArray(Object::Rectangle(
                                                r.llx + inset, r.lly + inset, r.urx - inset, r.ury - inset)));
            }
            if (i < labels.count && labels[i].length) {
                auto item = out.makeIndirectObject(Object::newDictionary());
                item.replaceKey("/Parent", outline);
                item.replaceKey("/Title", Object::newUnicodeString(labels[i].UTF8String));
                item.replaceKey("/Dest",
                                Object::newArray(std::vector<Object>{copy, Object::newName("/Fit")}));
                if (count++) {
                    last.replaceKey("/Next", item);
                    item.replaceKey("/Prev", last);
                } else
                    outline.replaceKey("/First", item);
                last = item;
            }
        }
        for (auto &[key, group] : groups) {
            std::vector<Object> original, transformed, fields;
            std::vector<size_t> sizes;
            std::set<QPDFObjGen> oldFields;
            for (auto &[from, copy] : group) {
                auto annots = from.getKey("/Annots");
                auto list = annots.isArray() ? annots.getArrayAsVector() : std::vector<Object>{};
                original.insert(original.end(), list.begin(), list.end());
                sizes.push_back(list.size());
            }
            if (original.empty())
                continue;
            target.transformAnnotations(Object::newArray(original), transformed, fields, oldFields,
                                        QPDFMatrix(), inputs.at(key.first).get(), forms.at(key.first).get());
            if (transformed.size() != original.size())
                return nil;
            size_t pos = 0;
            std::set<QPDFObjGen> included;
            for (size_t i = 0; i < group.size(); ++i) {
                if (!sizes[i])
                    continue;
                auto copy = group[i].second;
                auto list = Object::newArray();
                for (size_t n = 0; n < sizes[i]; ++n) {
                    auto annotation = transformed.at(pos++);
                    annotation.replaceKey("/P", copy);
                    included.insert(annotation.getObjGen());
                    list.appendItem(annotation);
                }
                copy.replaceKey("/Annots", list);
            }
            // Avoid exporting a partially selected widget family with hidden sibling answers.
            std::vector<Object> pending = fields;
            std::set<QPDFObjGen> checked;
            while (!pending.empty()) {
                auto field = pending.back();
                pending.pop_back();
                if (!checked.insert(field.getObjGen()).second)
                    continue;
                if (field.getKey("/Subtype").isNameAndEquals("/Widget") && !included.count(field.getObjGen()))
                    return nil;
                auto kids = field.getKey("/Kids");
                if (kids.isArray())
                    for (auto kid : kids.getArrayAsVector())
                        pending.push_back(kid);
            }
            target.addAndRenameFormFields(fields);
        }
        if (count) {
            outline.replaceKey("/Last", last);
            outline.replaceKey("/Count", Object::newInteger(count));
            outline.replaceKey("/Type", Object::newName("/Outlines"));
            out.getRoot().replaceKey("/Outlines", outline);
        }
        for (auto &input : inputs)
            if (input->anyWarnings())
                return nil;
        return writePDF(out, @"");
    } catch (...) {
        return nil;
    }
}
