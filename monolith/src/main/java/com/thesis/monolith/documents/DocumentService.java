package com.thesis.monolith.documents;

import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.util.UUID;

@Service
@RequiredArgsConstructor
@Slf4j
public class DocumentService {

    private final DocumentRepository documentRepository;
    private final MeterRegistry meterRegistry;
    private Timer generateTimer;

    @jakarta.annotation.PostConstruct
    void init() {
        generateTimer = Timer.builder("document.generation.duration")
            .publishPercentiles(0.5, 0.95, 0.99)
            .register(meterRegistry);
    }

    @Transactional
    public Document generateInvoice(UUID orderId, String customerId, BigDecimal amount) {
        return generateTimer.record(() -> doGenerate(orderId, customerId, amount));
    }

    private Document doGenerate(UUID orderId, String customerId, BigDecimal amount) {
        // Simulate PDF generation work (CPU-bound operation)
        byte[] payload = simulatePdfBuild();

        Document doc = Document.builder()
            .orderId(orderId)
            .customerId(customerId)
            .documentType("INVOICE")
            .amount(amount)
            .sizeBytes(payload.length)
            .build();

        return documentRepository.save(doc);
    }

    /**
     * Simulates the cost of building a PDF: hashing operations producing a buffer.
     * Roughly 15-30ms of CPU work per call.
     */
    private byte[] simulatePdfBuild() {
        byte[] buf = new byte[8192];
        int rounds = 5000 + (int)(Math.random() * 5000);
        long acc = 0;
        for (int i = 0; i < rounds; i++) {
            acc = acc * 31 + i;
            buf[i & 8191] = (byte)(acc & 0xFF);
        }
        return buf;
    }
}
