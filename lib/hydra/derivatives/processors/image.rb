# frozen_string_literal: true
require 'mini_magick'
require 'open3'
require 'ruby-vips'
require 'tmpdir'

module Hydra::Derivatives::Processors
  class Image < Processor
    class Jp2DecodeError < StandardError; end

    class_attribute :timeout
    # Magic bytes of a JP2 file and of a bare J2K codestream.
    class_attribute :jp2_signatures, default: ["\x00\x00\x00\x0CjP  \r\n\x87\n".b, "\xFF\x4F\xFF\x51".b].freeze
    # Process.spawn limits for the OpenJPEG tools that read JP2 sources; macOS rejects RLIMIT_AS.
    class_attribute :jp2_decoder_limits, default: { rlimit_cpu: 60 }.merge(RUBY_PLATFORM.include?('linux') ? { rlimit_as: 2 * 1024**3 } : {})

    def process
      timeout ? process_with_timeout : create_resized_image
    end

    def process_with_timeout
      Timeout.timeout(timeout) { create_resized_image }
    rescue Timeout::Error
      raise Hydra::Derivatives::TimeoutError, "Unable to process image derivative\nThe command took longer than #{timeout} seconds to execute"
    end

    protected

      # When resizing images, it is necessary to flatten any layers, otherwise the background
      # may be completely black. This happens especially with PDFs. See #110
      def create_resized_image
        if Hydra::Derivatives::ImageService.processor == :graphicsmagick
          create_resized_image_with_graphicsmagick
        elsif Hydra::Derivatives::ImageService.processor == :libvips
          create_resized_image_with_libvips
        else
          create_resized_image_with_imagemagick
        end
      end

      def create_resized_image_with_graphicsmagick
        Hydra::Derivatives::Logger.debug('[ImageProcessor] Using GraphicsMagick image resize method')
        create_image do |temp_file|
          if size
            # remove layers and resize using convert instead of mogrify
            MiniMagick::Tool::Convert.new do |cmd|
              cmd << temp_file.path # input
              cmd.flatten
              cmd.resize(size)
              cmd << temp_file.path # output
            end
          end
        end
      end

      def create_resized_image_with_imagemagick
        Hydra::Derivatives::Logger.debug('[ImageProcessor] Using ImageMagick image resize method')
        create_image do |temp_file|
          if size
            temp_file.flatten
            temp_file.resize(size)
          end
        end
      end

      # Vips::Image.thumbnail reads the file itself, so it can shrink on load, e.g. decode a JP2's reduced resolution.
      def create_resized_image_with_libvips
        Hydra::Derivatives::Logger.debug('[ImageProcessor] Using libvips resize method')
        return create_image unless size

        width, height, option = size.match(/(\d+)x(\d+)(.)?/).captures.then { |w, h, o| [w.to_i, h.to_i, o] }
        source = vips_page ? "#{source_path}[page=#{vips_page}]" : source_path
        return create_image unless vips_resizes?(Vips::Image.new_from_file(source), width, height, option)

        options = option == '!' ? { height: height, size: :force } : { height: height }
        write_image_with_vips(Vips::Image.thumbnail(source, width, **options), directives)
      end

      # ImageMagick's > and < geometry flags. libvips 8.16 and earlier mis-size JP2s with size: :down or :up, so they're checked here.
      def vips_resizes?(image, width, height, option)
        case option
        when '>' then image.width > width || image.height > height
        when '<' then image.width < width && image.height < height
        else true
        end
      end

      def create_image(&block)
        if Hydra::Derivatives::ImageService.processor == :libvips
          image = block_given? ? yield(load_image_transformer) : load_image_transformer
          write_image_with_vips(image, directives)
        else
          create_image_with_magick(&block)
        end
      end

      def create_image_with_magick
        image = load_image_transformer
        xfrm = selected_layers(image)
        yield(xfrm) if block_given?
        xfrm.format(directives.fetch(:format))
        xfrm.quality(quality.to_s) if quality
        write_image(xfrm)
      ensure
        remove_temp_files(image, xfrm)
      end

      # A converted layer is written next to the source's tempfile, and only the source owns a tempfile.
      def remove_temp_files(image, xfrm)
        return unless image.is_a?(MiniMagick::Image)

        FileUtils.rm_f(xfrm.path) if xfrm.is_a?(MiniMagick::Image) && !xfrm.equal?(image) && xfrm.path != image.path
        image.destroy!
      end

      def write_image(xfrm)
        output_io = StringIO.new
        xfrm.write(output_io)
        output_io.rewind
        output_file_service.call(output_io, directives)
      end

      def write_image_with_vips(image, directives)
        output_io = StringIO.new
        format = directives.fetch(:format, "jpg")
        format_string = ".#{format}#{"[Q=#{quality}]" if quality}"
        output_io.write(image.write_to_buffer(format_string))
        output_io.rewind
        output_file_service.call(output_io, directives)
      end

      # Override this method if you want a different transformer, or need to load the
      # raw image from a different source (e.g. external file)
      def load_image_transformer
        if Hydra::Derivatives::ImageService.processor == :libvips
          selected_vips_layers(source_path)
        else
          level = jp2_reduction_level
          level&.positive? ? open_reduced_jp2(level) : MiniMagick::Image.open(source_path)
        end
      end

      # A JP2 stores lower resolutions, so a thumbnail can decode one of those instead of the full image.
      def open_reduced_jp2(level)
        Dir.mktmpdir do |dir|
          reduced = File.join(dir, 'reduced.tif')
          output, status = Open3.capture2e('opj_decompress', '-i', source_path, '-o', reduced, '-r', level.to_s, **jp2_decoder_limits)
          # ImageMagick decodes JP2s with OpenJPEG too, without these limits, so don't fall back to it.
          raise Jp2DecodeError, "opj_decompress failed (#{status}): #{output.lines.last(5).join}" unless status.success?

          MiniMagick::Image.open(reduced)
        end
      end

    private

      def size
        directives.fetch(:size, nil)
      end

      def quality
        directives.fetch(:quality, nil)
      end

      def selected_layers(image)
        if /pdf/i.match?(image.type)
          image.layers[directives.fetch(:layer, 0)]
        elsif directives.fetch(:layer, false)
          image.layers[directives.fetch(:layer)]
        else
          image
        end
      end

      # The smallest stored level that's still at least 2x the resize output on both sides, so the resize still downsamples.
      def jp2_reduction_level
        return unless size && jp2_source?

        geometry = jp2_geometry
        return unless geometry

        output_width, output_height = resize_output_size(*jp2_reduced_size(geometry, 0))
        return unless output_width

        (geometry.last - 1).downto(1).find do |level|
          width, height = jp2_reduced_size(geometry, level)
          width >= 2 * output_width && height >= 2 * output_height
        end
      end

      # ImageMagick's output size for W, xH or WxH, optionally with >; nil for any other geometry.
      def resize_output_size(width, height)
        box_width, box_height = size.match(/\A(\d+)?(?:x(\d+))?>?\z/)&.captures
        scale = [box_width && box_width.to_f / width, box_height && box_height.to_f / height].compact.min
        [[width * scale, 1].max, [height * scale, 1].max] if scale
      end

      # OpenJPEG halves the image's reference grid at each level, rounding up.
      def jp2_reduced_size(geometry, level)
        x0, y0, x1, y1 = geometry
        divisor = 2**level
        [x1.fdiv(divisor).ceil - x0.fdiv(divisor).ceil, y1.fdiv(divisor).ceil - y0.fdiv(divisor).ceil]
      end

      def jp2_source?
        header = File.binread(source_path, 12).to_s
        jp2_signatures.any? { |signature| header.start_with?(signature) }
      end

      # The image area's corners and resolution count; nil when OpenJPEG isn't installed or the header is unusable.
      def jp2_geometry
        output, status = Open3.capture2e('opj_dump', '-i', source_path, **jp2_decoder_limits)
        return unless status.success?

        origin = output.match(/x0=(\d+), y0=(\d+)/)
        extent = output.match(/x1=(\d+), y1=(\d+)/)
        resolutions = output[/numresolutions=(\d+)/, 1].to_i
        return unless origin && extent

        x0, y0, x1, y1 = [origin[1], origin[2], extent[1], extent[2]].map(&:to_i)
        [x0, y0, x1, y1, resolutions] if x1 > x0 && y1 > y0 && resolutions.positive?
      rescue SystemCallError
        nil
      end

      def selected_vips_layers(source_path)
        if vips_page
          Vips::Image.new_from_file(source_path, page: vips_page)
        else
          Vips::Image.new_from_file(source_path)
        end
      end

      # Vips specifies PDF layers at load time.
      def vips_page
        return @vips_page if defined?(@vips_page)

        layer = directives.fetch(:layer, false)
        @vips_page = layer if layer && Vips::Image.new_from_file(source_path).get('vips-loader') == 'pdfload'
      end
  end
end
