# frozen_string_literal: true
require 'spec_helper'

describe Hydra::Derivatives::Processors::Image do
  subject { described_class.new(file_name, directives) }

  let(:file_name) { 'file_name' }

  context 'using ImageMagick as the image processor' do
    before do
      allow(MiniMagick).to receive(:cli).and_return(:imagemagick)
    end

    around do |example|
      cached_image_processor = ENV['IMAGE_PROCESSOR']
      ENV['IMAGE_PROCESSOR'] = 'imagemagick'
      example.run
      ENV['IMAGE_PROCESSOR'] = cached_image_processor
    end

    context 'when arguments are passed as a hash' do
      before do
        allow(subject).to receive(:load_image_transformer).and_return(mock_image)
      end

      context 'with a multi-page pdf source file' do
        let(:first_page)  { instance_double('MockPage') }
        let(:second_page) { instance_double('MockPage') }
        let(:mock_image)  { instance_double('MockImageOfPdf', layers: [first_page, second_page]) }

        before do
          allow(mock_image).to receive(:type).and_return('PDF')
          allow(first_page).to receive(:combine_options) { |&block| block.call(first_page) }
          allow(second_page).to receive(:combine_options) { |&block| block.call(second_page) }
          allow(mock_image).to receive(:combine_options) { |&block| block.call(mock_image) }
        end

        context 'when default' do
          let(:directives) { { label: :thumb, size: '200x300>', format: 'png', quality: 75 } }

          it 'uses the first page' do
            expect(first_page).to receive(:flatten)
            expect(second_page).not_to receive(:flatten)
            expect(first_page).to receive(:resize).with('200x300>')
            expect(second_page).not_to receive(:resize)
            expect(first_page).to receive(:format).with('png')
            expect(second_page).not_to receive(:format)
            expect(first_page).to receive(:quality).with('75')
            expect(second_page).not_to receive(:quality)
            expect(subject).to receive(:write_image).with(first_page)
            subject.process
          end
        end

        context 'when specifying a layer' do
          let(:directives) { { label: :thumb, size: '200x300>', format: 'png', quality: 75, layer: 1 } }

          it 'uses the second page' do
            expect(second_page).to receive(:flatten)
            expect(first_page).not_to receive(:flatten)
            expect(second_page).to receive(:resize).with('200x300>')
            expect(first_page).not_to receive(:resize)
            expect(second_page).to receive(:format).with('png')
            expect(first_page).not_to receive(:format)
            expect(second_page).to receive(:quality).with('75')
            expect(first_page).not_to receive(:quality)
            expect(subject).to receive(:write_image).with(second_page)
            subject.process
          end
        end
      end

      context 'with an image source file' do
        before { allow(mock_image).to receive(:type).and_return('JPEG') }

        context 'when default' do
          let(:mock_image) { instance_double('MockImage') }
          let(:directives) { { label: :thumb, size: '200x300>', format: 'png', quality: 75 } }

          before do
            allow(mock_image).to receive(:combine_options) { |&block| block.call(mock_image) }
          end

          it 'uses the image file' do
            expect(mock_image).not_to receive(:layers)
            expect(mock_image).to receive(:flatten)
            expect(mock_image).to receive(:resize).with('200x300>')
            expect(mock_image).to receive(:format).with('png')
            expect(mock_image).to receive(:quality).with('75')
            expect(subject).to receive(:write_image).with(mock_image)
            subject.process
          end
        end

        context 'when specifying a layer' do
          let(:first_layer)  { instance_double('MockPage') }
          let(:second_layer) { instance_double('MockPage') }
          let(:mock_image)   { instance_double('MockImage', layers: [first_layer, second_layer]) }
          let(:directives)   { { label: :thumb, size: '200x300>', format: 'png', quality: 75, layer: 1 } }

          before do
            allow(first_layer).to receive(:combine_options) { |&block| block.call(first_layer) }
            allow(second_layer).to receive(:combine_options) { |&block| block.call(second_layer) }
            allow(mock_image).to receive(:combine_options) { |&block| block.call(mock_image) }
          end

          it 'uses the layer' do
            expect(second_layer).to receive(:flatten)
            expect(first_layer).not_to receive(:flatten)
            expect(second_layer).to receive(:resize).with('200x300>')
            expect(first_layer).not_to receive(:resize)
            expect(second_layer).to receive(:format).with('png')
            expect(first_layer).not_to receive(:format)
            expect(second_layer).to receive(:quality).with('75')
            expect(first_layer).not_to receive(:quality)
            expect(subject).to receive(:write_image).with(second_layer)
            subject.process
          end
        end
      end
    end

    describe '#process' do
      let(:directives) { { size: '100x100>', format: 'png' } }

      context 'when a timeout is set' do
        before do
          subject.timeout = 0.1
          allow(subject).to receive(:create_resized_image) { sleep 0.2 }
        end
        it 'raises a timeout exception' do
          expect { subject.process }.to raise_error Hydra::Derivatives::TimeoutError
        end
      end

      context 'when not set' do
        before { subject.timeout = nil }
        it 'processes without a timeout' do
          expect(subject).to receive(:process_with_timeout).never
          expect(subject).to receive(:create_resized_image).once
          subject.process
        end
      end

      context 'when running the complete command', requires_imagemagick: true do
        let(:file_name) { File.join(fixture_path, "test.tif") }

        it 'calls the ImageMagick version of create_resized_image' do
          expect(subject).to receive(:create_resized_image_with_imagemagick)
          subject.process
        end

        it 'converts the image' do
          expect(Hydra::Derivatives::PersistBasicContainedOutputFileService).to receive(:call).with(kind_of(StringIO), directives)
          subject.process
        end
      end

      context 'when garbage collection runs after a layer is selected', requires_imagemagick: true do
        let(:file_name) { File.join(fixture_path, "test.tif") }
        let(:directives) { { size: '100x100>', format: 'png', layer: 0 } }

        before do
          allow(subject).to receive(:size).and_wrap_original do |original|
            GC.start
            original.call
          end
        end

        it 'converts the layer' do
          expect(Hydra::Derivatives::PersistBasicContainedOutputFileService).to receive(:call).with(kind_of(StringIO), directives)
          subject.process
        end
      end

      context 'when it finishes', requires_imagemagick: true do
        let(:file_name) { File.join(fixture_path, "test.tif") }
        let(:tmpdir) { Dir.mktmpdir }

        before do
          allow(MiniMagick).to receive(:tmpdir).and_return(tmpdir)
          allow(Hydra::Derivatives::PersistBasicContainedOutputFileService).to receive(:call)
        end

        after { FileUtils.rm_rf(tmpdir) }

        it 'removes its temporary files' do
          subject.process
          expect(Dir.children(tmpdir)).to be_empty
        end

        context 'with a layer' do
          let(:directives) { { size: '100x100>', format: 'png', layer: 0 } }

          it 'removes its temporary files' do
            subject.process
            expect(Dir.children(tmpdir)).to be_empty
          end
        end
      end

      context 'with a JP2 source file', requires_imagemagick: true do
        subject { described_class.new(file_name, directives, output_file_service: output_file_service) }

        let(:file_name) { File.join(fixture_path, 'test.jp2') }
        let(:directives) { { size: '50x50>', format: 'png' } }
        let(:written) { StringIO.new }
        let(:output_file_service) { ->(io, _directives) { written.write(io.read) } }
        let(:thumbnail_dimensions) { MiniMagick::Image.read(written.string).dimensions }

        before do
          allow(Open3).to receive(:capture2e).and_call_original
          allow(MiniMagick::Image).to receive(:open).and_call_original
          # Not every ImageMagick build reads JP2, so stand the TIFF it was made from in for a full decode.
          full_decode = MiniMagick::Image.open(File.join(fixture_path, 'test.tif'))
          allow(MiniMagick::Image).to receive(:open).with(file_name).and_return(full_decode)
        end

        it 'decodes a reduced resolution level under the decoder limits' do
          subject.process

          expect(Open3).to have_received(:capture2e)
            .with('opj_decompress', '-i', file_name, '-o', kind_of(String), '-r', '1', **described_class.jp2_decoder_limits)
          expect(MiniMagick::Image).not_to have_received(:open).with(file_name)
          expect(thumbnail_dimensions).to eq [39, 50]
          expect(described_class.jp2_decoder_limits).to include(rlimit_cpu: 60)
        end

        context 'when the JP2 is no larger than the output' do
          let(:directives) { { size: '400x400>', format: 'png' } }

          it 'decodes the full image' do
            subject.process

            expect(Open3).not_to have_received(:capture2e).with('opj_decompress', any_args)
            expect(thumbnail_dimensions).to eq [300, 386]
          end
        end

        context 'when OpenJPEG is not installed' do
          before { allow(Open3).to receive(:capture2e).with('opj_dump', any_args).and_raise(Errno::ENOENT) }

          it 'decodes the full image' do
            subject.process

            expect(thumbnail_dimensions).to eq [39, 50]
          end
        end

        context 'when the JP2 header has no usable size' do
          let(:dump) { "x0=0, y0=0\nx1=0, y1=0\nnumresolutions=4\n" }

          before { allow(Open3).to receive(:capture2e).with('opj_dump', any_args).and_return([dump, instance_double(Process::Status, success?: true)]) }

          it 'decodes the full image' do
            subject.process

            expect(Open3).not_to have_received(:capture2e).with('opj_decompress', any_args)
            expect(thumbnail_dimensions).to eq [39, 50]
          end
        end

        context 'when opj_decompress fails' do
          let(:status) { instance_double(Process::Status, success?: false, to_s: 'pid 1 exit 1') }

          before { allow(Open3).to receive(:capture2e).with('opj_decompress', any_args).and_return(["[ERROR] bad codestream\n", status]) }

          it 'raises instead of decoding the full image' do
            expect { subject.process }.to raise_error(described_class::Jp2DecodeError, /bad codestream/)
            expect(MiniMagick::Image).not_to have_received(:open).with(file_name)
          end
        end

        describe 'choosing a resolution level' do
          # [description, resize geometry, [x0, y0, x1, y1, resolutions], level]
          [
            ['a 27 MP scan', '200x150>', [0, 0, 6000, 4470, 6], 3],
            ['a wide scroll', '200x150>', [0, 0, 100_000, 500, 8], 7],
            ['a wide scroll with few levels', '200x150>', [0, 0, 100_000, 500, 6], 5],
            ['a tall scroll whose output is 1px wide', '200x150>', [0, 0, 500, 100_000, 10], 8],
            ['an image exactly 2x the output', '200x150', [0, 0, 800, 600, 4], 1],
            ['an image under 2x the output', '201x151', [0, 0, 800, 600, 4], nil],
            ['an image offset on its grid', '200x150', [1, 1, 801, 601, 4], 1],
            ['a height-only geometry', 'x150', [0, 0, 6000, 4470, 6], 3],
            ['a width-only geometry', '200', [0, 0, 6000, 4470, 6], 3],
            ['an enlarging geometry', '8000x8000>', [0, 0, 6000, 4470, 6], nil],
            ['a percentage', '50%', [0, 0, 6000, 4470, 6], nil],
            ['a forced size', '200x150!', [0, 0, 6000, 4470, 6], nil],
            ['a fill', '200x150^', [0, 0, 6000, 4470, 6], nil],
            ['an area', '@40000', [0, 0, 6000, 4470, 6], nil],
            ['an offset', '200x150+10+10', [0, 0, 6000, 4470, 6], nil]
          ].each do |description, geometry, (x0, y0, x1, y1, resolutions), level|
            it "picks #{level.inspect} for #{description} (#{geometry})" do
              dump = "x0=#{x0}, y0=#{y0}\nx1=#{x1}, y1=#{y1}\nnumresolutions=#{resolutions}\n"
              allow(Open3).to receive(:capture2e).with('opj_dump', any_args).and_return([dump, instance_double(Process::Status, success?: true)])

              expect(described_class.new(file_name, size: geometry).send(:jp2_reduction_level)).to eq level
            end
          end
        end
      end
    end
  end

  context 'using GraphicsMagick' do
    let(:directives) { { size: '100x100>', format: 'png' } }
    let(:file_name) { File.join(fixture_path, "test.tif") }

    before do
      allow(MiniMagick).to receive(:cli).and_return(:graphicsmagick)
    end

    around do |example|
      cached_image_processor = ENV['IMAGE_PROCESSOR']
      ENV['IMAGE_PROCESSOR'] = 'graphicsmagick'
      example.run
      ENV['IMAGE_PROCESSOR'] = cached_image_processor
    end

    it 'calls the GraphicsMagick version of create_resized_image' do
      expect(subject).to receive(:create_resized_image_with_graphicsmagick)
      subject.process
    end

    context 'when running the complete command' do
      let(:file_name) { File.join(fixture_path, 'test.tif') }

      it 'converts the image' do
        expect(Hydra::Derivatives::PersistBasicContainedOutputFileService).to receive(:call).with(kind_of(StringIO), directives)
        subject.process
      end
    end
  end

  context 'using libvips' do
    let(:mock_image) { double }

    before do
      allow(subject).to receive(:write_image_with_vips).and_call_original
      allow(mock_image).to receive(:write_to_buffer)
    end

    around do |example|
      cached_image_processor = ENV['IMAGE_PROCESSOR']
      ENV['IMAGE_PROCESSOR'] = 'libvips'
      example.run
      ENV['IMAGE_PROCESSOR'] = cached_image_processor
    end

    context 'with an image source file' do
      before do
        allow(Vips::Image).to receive(:thumbnail).and_return(mock_image)
        allow(subject.output_file_service).to receive(:call)
      end

      context 'with size directive' do
        let(:file_name) { File.join(fixture_path, "test.tif") }

        context 'when shrinking image down' do
          let(:directives) { { label: :thumb, size: '200x300>', format: 'png', quality: 75 } }

          it 'interprets size directives from imagemagick/graphicsmagick syntax' do
            expect(Vips::Image).to receive(:thumbnail).with(file_name, 200, height: 300)
            subject.process
          end

          it 'writes the image file using format and quality directives' do
            expect(subject).to receive(:write_image_with_vips).with(mock_image, directives)
            expect(mock_image).to receive(:write_to_buffer).with('.png[Q=75]')
            subject.process
          end
        end

        context 'when sizing image up' do
          let(:directives) { { label: :thumb, size: '400x500<' } }

          it 'interprets size directives from imagemagick/graphicsmagick syntax' do
            expect(Vips::Image).to receive(:thumbnail).with(file_name, 400, height: 500)
            subject.process
          end
        end

        context 'when the image is already larger than an enlarge-only size' do
          let(:directives) { { label: :thumb, size: '200x300<' } }

          it 'leaves it at full size' do
            expect(Vips::Image).not_to receive(:thumbnail)
            subject.process
          end
        end

        context 'when the image already fits a shrink-only size' do
          let(:directives) { { label: :thumb, size: '400x500>' } }

          it 'leaves it at full size' do
            expect(Vips::Image).not_to receive(:thumbnail)
            subject.process
          end
        end

        context 'when ignoring original aspect ratio' do
          let(:directives) { { label: :thumb, size: '200x300!' } }

          it 'interprets size directives from imagemagick/graphicsmagick syntax' do
            expect(Vips::Image).to receive(:thumbnail).with(file_name, 200, height: 300, size: :force)
            subject.process
          end
        end
      end
    end

    context 'with a pdf source file' do
      before do
        allow(subject.output_file_service).to receive(:call)
        allow(Vips::Image).to receive(:new_from_file).with(any_args).and_call_original
      end

      let(:file_name) { File.join(fixture_path, "multipage.pdf") }

      context 'when no layer directive is specified' do
        let(:directives) { { label: :thumb, size: '100x100>', format: 'png', quality: 75 } }

        it 'does not load the file with a specific page (i.e. defaults to first page)' do
          expect(Vips::Image).to receive(:thumbnail).with(file_name, 100, height: 100).and_call_original
          subject.process
        end
      end

      context 'when specifying a layer' do
        let(:directives) { { label: :thumb, size: '100x100>', format: 'png', quality: 75, layer: 1 } }

        it 'loads the file with the specified page' do
          expect(Vips::Image).to receive(:thumbnail).with("#{file_name}[page=1]", 100, height: 100).and_call_original
          subject.process
        end
      end

      context 'without a size directive' do
        let(:directives) { { label: :access, format: 'png', layer: 1 } }

        it 'loads the specified page at full size' do
          expect(Vips::Image).to receive(:new_from_file).with(file_name, page: 1)
          subject.process
        end
      end

      context 'without size or layer directives' do
        let(:directives) { { label: :access, format: 'png' } }

        it 'loads the first page at full size' do
          expect(Vips::Image).to receive(:new_from_file).with(file_name)
          subject.process
        end
      end
    end

    context 'when running the complete command' do
      let(:directives) { { size: '100x100>', format: 'png' } }

      context 'with a JP2' do
        let(:file_name) { File.join(fixture_path, "test.jp2") }
        let(:output) { [] }

        before do
          allow(Hydra::Derivatives::PersistBasicContainedOutputFileService).to receive(:call) { |io, _| output << io.read }
        end

        it 'builds the thumbnail from the file, so libvips can read a reduced resolution instead of decoding it in full' do
          expect(Vips::Image).to receive(:thumbnail).with(file_name, 100, height: 100).and_call_original
          subject.process
          thumbnail = Vips::Image.new_from_buffer(output.first, '')
          expect([thumbnail.width, thumbnail.height].max).to eq 100
        end
      end

      context 'with an image' do
        let(:file_name) { File.join(fixture_path, "test.tif") }

        it 'calls the libvips version of create_resized_image' do
          expect(subject).to receive(:create_resized_image_with_libvips)
          subject.process
        end

        it 'converts the image' do
          expect(Hydra::Derivatives::PersistBasicContainedOutputFileService).to receive(:call).with(kind_of(StringIO), directives)
          subject.process
        end
      end
    end
  end

  context 'using default processor (imagemagick)' do
    before do
      allow(MiniMagick).to receive(:cli).and_return(:imagemagick)
    end

    around do |example|
      cached_image_processor = ENV['IMAGE_PROCESSOR']
      ENV['IMAGE_PROCESSOR'] = nil
      example.run
      ENV['IMAGE_PROCESSOR'] = cached_image_processor
    end

    context 'when arguments are passed as a hash' do
      before do
        allow(subject).to receive(:load_image_transformer).and_return(mock_image)
      end

      context 'with an image source file' do
        before { allow(mock_image).to receive(:type).and_return('JPEG') }

        context 'when default' do
          let(:mock_image) { instance_double('MockImage') }
          let(:directives) { { label: :thumb, size: '200x300>', format: 'png', quality: 75 } }

          before do
            allow(mock_image).to receive(:combine_options) { |&block| block.call(mock_image) }
          end

          it 'uses the image file' do
            expect(mock_image).not_to receive(:layers)
            expect(mock_image).to receive(:flatten)
            expect(mock_image).to receive(:resize).with('200x300>')
            expect(mock_image).to receive(:format).with('png')
            expect(mock_image).to receive(:quality).with('75')
            expect(subject).to receive(:write_image).with(mock_image)
            subject.process
          end
        end
      end
    end
  end
end
